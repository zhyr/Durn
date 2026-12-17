//! durn-dictc — 启椟 Durn 开放语料编译器（构建期 Rust 工具）
//!
//! 把 Durn 自建词库 + squirrel / hallelujahIM / rime-ice 的公开基础词库
//! 合并转换成 DDB v1 紧凑二进制，供 C++17 运行时引擎 mmap 零拷贝加载。
//! 运行期因此不需要解析 YAML/TSV/JSON，也不需要分配海量小对象。
//!
//! 用法：
//!   durn-dictc --manifest assets/lexicon-sources.tsv --max-tier 2 \
//!              --output dist/durn-base.ddb --verify --stats-json dist/durn-base.sources.json
//!   durn-dictc --input assets/durn-base.tsv --format tsv --output minimal.ddb
//!   durn-dictc --manifest ... --source ~/mine.dict.yaml --source-format rime --source-tier 2
//!
//! 来源与许可证见 reports/LEXICON_SOURCES.md；DDB 布局见 Sources/DurnEngineC/include/DurnEngineC.h。
//! 刻意不引入任何第三方 crate，纯 std，便于在没有网络的构建机上编译。

use std::collections::{HashMap, HashSet};
use std::env;
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::Instant;

const MAGIC: &[u8; 8] = b"DURNDB01";
const VERSION: u32 = 1;
const HEADER_SIZE: usize = 24;
const ENTRY_SIZE: usize = 32;
const MAX_WORD_BYTES: usize = 96;
const MAX_READING_BYTES: usize = 100;
const MAX_ABBREV_BYTES: usize = 48;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Format {
    Tsv,
    Rime,
    RimeFreq,
    RimeAuto,
    RimeAutoLiterary,
    RimeEn,
    RimePhrase,
    RimeCnEn,
}

impl Format {
    fn parse(raw: &str) -> Result<Format, String> {
        match raw.trim() {
            "tsv" => Ok(Format::Tsv),
            "rime" => Ok(Format::Rime),
            "rime-freq" => Ok(Format::RimeFreq),
            "rime-auto" => Ok(Format::RimeAuto),
            "rime-auto-literary" => Ok(Format::RimeAutoLiterary),
            "rime-en" => Ok(Format::RimeEn),
            "rime-phrase" => Ok(Format::RimePhrase),
            "rime-cnen" => Ok(Format::RimeCnEn),
            other => Err(format!("未知格式: {} (tsv/rime/rime-freq/rime-auto/rime-auto-literary/rime-en/rime-phrase/rime-cnen)", other)),
        }
    }
    fn name(self) -> &'static str {
        match self {
            Format::Tsv => "tsv",
            Format::Rime => "rime",
            Format::RimeFreq => "rime-freq",
            Format::RimeAuto => "rime-auto",
            Format::RimeAutoLiterary => "rime-auto-literary",
            Format::RimeEn => "rime-en",
            Format::RimePhrase => "rime-phrase",
            Format::RimeCnEn => "rime-cnen",
        }
    }
}

#[derive(Clone, Debug)]
struct Source {
    id: String,
    project: String,
    license: String,
    format: Format,
    tier: u8,
    path: String,
}

#[derive(Clone, Debug)]
struct Entry {
    word: String,
    reading: String,
    abbrev: String,
    raw_freq: u64,
    /// 原始权重是否是明确数值（而不是缺省值/百分比）。单字去重与 tier
    /// 判定用它让 8105 的真实字频优先于朙月拼音的逐读音百分比。
    explicit_freq: bool,
    /// Rime 词典行没有真实词频的多字中文词条。它们靠默认权重参与召回，
    /// 不能与有真实语料词频的词同层竞争；写入 DDB 低置信标志，
    /// 运行期据此把候选降到扩展层（不删词、仍可翻页召回）。
    low_confidence: bool,
    /// 词条整体简繁属性：0=中性（简繁同形/ASCII），1=简体，2=繁体，
    /// 3=简繁混排。运行期按当前输出模式给相反属性的词条降权。
    script: u8,
    freq: u32,
    kind: u8,
    tier: u8,
    exact_only: bool,
    source: String,
}

struct SourceStat {
    source: Source,
    rows: usize,
    accepted: usize,
    contributed: usize,
    max_raw_freq: u64,
}

/// 编译期去重 / 体积审计。写进 `durn-base.sources.json`，便于复核「重复量」
/// 与「字符串池去重收益」，而不是只凭感觉裁剪词库。
struct AuditStats {
    raw_accepted: usize,
    duplicates_removed: usize,
    distinct_words: usize,
    multi_reading_words: usize,
    /// 不去重时字符串池需要写入的字节数（word + reading + abbrev 求和）。
    string_bytes: u64,
    /// 三个字段各自唯一字符串的字节和，即去重后的理论最小值。
    unique_bytes: u64,
    /// 实际写入池的字节数（等于 unique_bytes，留作回归校验）。
    written_bytes: u64,
}

struct Options {
    input: String,
    output: String,
    format: Format,
    manifest: Option<String>,
    root: PathBuf,
    sources: Vec<Source>,
    max_tier: u8,
    verify: bool,
    stats_json: Option<String>,
}

fn usage() -> &'static str {
    "durn-dictc --manifest <sources.tsv> [--max-tier 0..3] --output <file.ddb> [--verify]\n\
                [--stats-json <file.json>] [--source <file> --source-format <fmt> --source-tier <0..3>]\n\
     durn-dictc --input <file> --format <tsv|rime> --output <file.ddb> [--extra <file> --extra-format <fmt>]\n\
     manifest 列: id / project / license / format / tier / path / note（Tab 分隔，# 注释）\n\
     格式: tsv | rime(词+拼音+权重) | rime-freq(词+权重，仅加权) | rime-auto(无注音，按字表注音)\n\
           | rime-auto-literary(整句精确召回) | rime-en(英文) | rime-phrase(自定义编码) | rime-cnen(中英混输)"
}

fn parse_args() -> Result<Options, String> {
    let mut options = Options {
        input: String::new(),
        output: String::new(),
        format: Format::Tsv,
        manifest: None,
        root: env::current_dir().unwrap_or_else(|_| PathBuf::from(".")),
        sources: Vec::new(),
        max_tier: 2,
        verify: false,
        stats_json: None,
    };
    // 单文件快捷源（--source / --extra）先攒起来，参数解析完再转成 Source。
    let mut quick: Vec<(String, Format, u8)> = Vec::new();
    let mut pending_path: Option<String> = None;
    let mut pending_format = Format::Tsv;
    let mut pending_tier: u8 = 2;
    let mut input_format = Format::Tsv;

    let args: Vec<String> = env::args().skip(1).collect();
    let mut index = 0;
    while index < args.len() {
        match args[index].as_str() {
            "--input" | "-i" => {
                index += 1;
                options.input = args.get(index).ok_or("--input 缺少参数")?.clone();
            }
            "--output" | "-o" => {
                index += 1;
                options.output = args.get(index).ok_or("--output 缺少参数")?.clone();
            }
            "--format" | "-f" => {
                index += 1;
                let value = args.get(index).ok_or("--format 缺少参数")?;
                input_format = Format::parse(value)?;
                options.format = input_format;
            }
            "--manifest" => {
                index += 1;
                options.manifest = Some(args.get(index).ok_or("--manifest 缺少参数")?.clone());
            }
            "--root" => {
                index += 1;
                options.root = PathBuf::from(args.get(index).ok_or("--root 缺少参数")?);
            }
            "--max-tier" => {
                index += 1;
                let value = args.get(index).ok_or("--max-tier 缺少参数")?;
                options.max_tier = value.parse::<u8>().map_err(|_| "--max-tier 必须是 0..3")?;
                if options.max_tier > 3 {
                    return Err("--max-tier 必须是 0..3".to_string());
                }
            }
            "--source" | "--extra" => {
                index += 1;
                let path = args.get(index).ok_or("--source 缺少参数")?.clone();
                if let Some(previous) = pending_path.take() {
                    quick.push((previous, pending_format, pending_tier));
                    pending_format = Format::Tsv;
                    pending_tier = 2;
                }
                pending_path = Some(path);
            }
            "--source-format" | "--extra-format" => {
                index += 1;
                pending_format = Format::parse(args.get(index).ok_or("--source-format 缺少参数")?)?;
            }
            "--source-tier" => {
                index += 1;
                pending_tier = args
                    .get(index)
                    .ok_or("--source-tier 缺少参数")?
                    .parse::<u8>()
                    .map_err(|_| "--source-tier 必须是 0..3")?;
                if pending_tier > 3 {
                    return Err("--source-tier 必须是 0..3".to_string());
                }
            }
            "--stats-json" => {
                index += 1;
                options.stats_json = Some(args.get(index).ok_or("--stats-json 缺少参数")?.clone());
            }
            "--verify" => options.verify = true,
            "--help" | "-h" => return Err(usage().to_string()),
            other => return Err(format!("未知参数: {}", other)),
        }
        index += 1;
    }
    if let Some(path) = pending_path {
        quick.push((path, pending_format, pending_tier));
    }
    if options.output.is_empty() {
        return Err(format!("缺少 --output\n{}", usage()));
    }
    if options.input.is_empty() && options.manifest.is_none() && quick.is_empty() {
        return Err(format!("缺少 --input / --manifest / --source\n{}", usage()));
    }

    // --manifest 的 path 相对仓库根解析。
    if let Some(manifest) = &options.manifest {
        let manifest_path = resolve(&options.root, manifest);
        options.sources.extend(parse_manifest(&manifest_path, &options.root)?);
    }
    if !options.input.is_empty() {
        options.sources.insert(
            0,
            Source {
                id: "input".to_string(),
                project: "durn".to_string(),
                license: "self-authored".to_string(),
                format: input_format,
                tier: 0,
                path: options.input.clone(),
            },
        );
    }
    for (path, format, tier) in quick {
        options.sources.push(Source {
            id: Path::new(&path)
                .file_stem()
                .and_then(|v| v.to_str())
                .unwrap_or("user-source")
                .to_string(),
            project: "user-import".to_string(),
            license: "user-provided".to_string(),
            format,
            tier,
            path,
        });
    }
    options
        .sources
        .retain(|source| source.tier <= options.max_tier);
    Ok(options)
}

fn resolve(root: &Path, path: &str) -> PathBuf {
    let candidate = PathBuf::from(path);
    if candidate.is_absolute() || path.starts_with('~') {
        if let Some(rest) = path.strip_prefix("~/") {
            if let Some(home) = env::var_os("HOME") {
                return PathBuf::from(home).join(rest);
            }
        }
        return candidate;
    }
    root.join(candidate)
}

fn parse_manifest(path: &Path, root: &Path) -> Result<Vec<Source>, String> {
    let file = File::open(path).map_err(|error| format!("打开清单失败 {}: {}", path.display(), error))?;
    let mut sources = Vec::new();
    for line in BufReader::new(file).lines() {
        let line = line.map_err(|error| format!("读取清单失败: {}", error))?;
        // 编辑器可能写 UTF-8 BOM；首行会因此被当成数据行。
        let trimmed = line.trim().trim_start_matches('\u{FEFF}').trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let fields: Vec<&str> = trimmed.split('\t').collect();
        if fields.len() < 6 {
            return Err(format!("清单行不足 6 列: {}", trimmed));
        }
        let tier = fields[4]
            .trim()
            .parse::<u8>()
            .map_err(|_| format!("清单 tier 非法: {}", fields[4]))?;
        if tier > 3 {
            return Err(format!("清单 tier 必须 0..3: {}", trimmed));
        }
        let relative = fields[5].trim();
        let full = resolve(root, relative);
        sources.push(Source {
            id: fields[0].trim().to_string(),
            project: fields[1].trim().to_string(),
            license: fields[2].trim().to_string(),
            format: Format::parse(fields[3])?,
            tier,
            path: full.to_string_lossy().into_owned(),
        });
    }
    if sources.is_empty() {
        return Err("清单为空".to_string());
    }
    Ok(sources)
}

fn kind_from(raw: &str) -> u8 {
    match raw.trim() {
        "word" => 1,
        "phrase" => 2,
        "sentence" => 3,
        "prompt" => 4,
        _ => 0,
    }
}

fn kind_by_length(word: &str) -> u8 {
    let length = word.chars().count();
    if length >= 8 { 3 } else if length >= 3 { 2 } else { 1 }
}

fn has_hanzi(word: &str) -> bool {
    word.chars().any(|ch| ('\u{3400}'..='\u{9FFF}').contains(&ch))
}

fn is_clean_ascii_reading(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_READING_BYTES
        && value
            .chars()
            .all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit())
}

fn is_clean_word(word: &str, require_hanzi: bool) -> bool {
    if word.is_empty() || word.len() > MAX_WORD_BYTES || word.chars().count() > 24 {
        return false;
    }
    if require_hanzi && !has_hanzi(word) {
        return false;
    }
    // 过滤 HTML 实体、文件路径、纯符号等上游噪声词条。
    if word.contains("&nbsp;") || word.contains("<") || word.contains(">") || word.starts_with('.') {
        return false;
    }
    true
}

/// Rime 拼音列常带声调符号（nǐ hǎo）、ü 或数字声调（terra: ling2），
/// 统一转成无声调 ASCII，与 C++ 引擎的音节表保持一致。
fn strip_tone(raw: &str) -> String {
    let mut result = String::with_capacity(raw.len());
    for ch in raw.chars() {
        let mapped = match ch {
            'ā' | 'á' | 'ǎ' | 'à' | 'a' => 'a',
            'ē' | 'é' | 'ě' | 'è' | 'e' => 'e',
            'ī' | 'í' | 'ǐ' | 'ì' | 'i' => 'i',
            'ō' | 'ó' | 'ǒ' | 'ò' | 'o' => 'o',
            'ū' | 'ú' | 'ǔ' | 'ù' | 'u' => 'u',
            'ǖ' | 'ǘ' | 'ǚ' | 'ǜ' | 'ü' | 'v' => 'v',
            'ń' | 'ň' | 'ǹ' | 'n' => 'n',
            'b' | 'c' | 'd' | 'f' | 'g' | 'h' | 'j' | 'k' | 'l' | 'm' | 'p' | 'q' | 'r'
            | 's' | 't' | 'w' | 'x' | 'y' | 'z' => ch,
            'A'..='Z' => ch.to_ascii_lowercase(),
            // 数字是声调标注（ling2 / qiu1），不是拼音内容；丢弃。
            '0'..='9' => continue,
            ' ' | '\t' | '\'' | '-' => continue,
            _ => continue,
        };
        result.push(mapped);
    }
    result
}

/// Rime 拼音列是空格分隔音节（"a ba fu"）：连写成 reading，取首字母成简拼。
fn rime_pinyin(raw: &str) -> (String, String) {
    let mut reading = String::new();
    let mut abbrev = String::new();
    for syllable in raw.split_whitespace() {
        let mapped = strip_tone(syllable);
        if mapped.is_empty() {
            continue;
        }
        if let Some(first) = mapped.chars().next() {
            abbrev.push(first);
        }
        reading.push_str(&mapped);
    }
    (reading, abbrev)
}

fn normalized_reading(raw: &str) -> String {
    raw.chars()
        .filter(|ch| ch.is_ascii_alphanumeric())
        .map(|ch| ch.to_ascii_lowercase())
        .collect()
}

fn parse_u64(raw: Option<&&str>) -> (u64, bool) {
    match raw.and_then(|value| value.trim().parse::<u64>().ok()) {
        Some(value) => (value, true),
        // 朙月拼音的多音字权重是「90.38%」这类百分比、大量行干脆没有第三列；
        // 这些都不是语料词频，按缺省值处理并标记为非明确数值。
        None => (100, false),
    }
}

struct ParseResult {
    entries: Vec<Entry>,
    boosts: Vec<(String, u64)>,
    rows: usize,
}

/// 《通用规范汉字表》8105 字及字频。只在编译期用于识别「冷僻字 / 异体字」，
/// 不放运行期，也不作为硬编码黑名单：字表本身来自开放的 ice.8105 源。
static STANDARD_CHAR_FREQ: OnceLock<HashMap<char, u64>> = OnceLock::new();

/// 单字简繁属性：0=中性，1=简体，2=繁体。数据来自 OpenCC 字符表，
/// 见 assets/han-script-map.tsv；不在表内的字按中性处理。
static SCRIPT_MAP: OnceLock<HashMap<char, u8>> = OnceLock::new();

const SCRIPT_NEUTRAL: u8 = 0;
const SCRIPT_SIMPLIFIED: u8 = 1;
const SCRIPT_TRADITIONAL: u8 = 2;
const SCRIPT_MIXED: u8 = 3;

fn load_script_map(root: &Path) -> HashMap<char, u8> {
    let path = root.join("assets/han-script-map.tsv");
    let Ok(file) = File::open(&path) else {
        eprintln!("[durn-dictc] 警告：缺少 {}，简繁属性按中性处理", path.display());
        return HashMap::new();
    };
    let mut map = HashMap::new();
    for line in BufReader::new(file).lines().map_while(Result::ok) {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let mut fields = trimmed.split('\t');
        let Some(ch) = fields.next().and_then(|value| value.chars().next()) else {
            continue;
        };
        let script = match fields.next().map(str::trim) {
            Some("S") => SCRIPT_SIMPLIFIED,
            Some("T") => SCRIPT_TRADITIONAL,
            _ => continue,
        };
        map.insert(ch, script);
    }
    map
}

/// 词条级简繁判定：同时出现简体和繁体字记混排；只有一种记单属性；
/// 简繁同形 / ASCII / 表外字记中性。
fn classify_script(word: &str) -> u8 {
    let Some(map) = SCRIPT_MAP.get() else {
        return SCRIPT_NEUTRAL;
    };
    let mut simplified = false;
    let mut traditional = false;
    for ch in word.chars() {
        match map.get(&ch) {
            Some(&SCRIPT_SIMPLIFIED) => simplified = true,
            Some(&SCRIPT_TRADITIONAL) => traditional = true,
            _ => {}
        }
    }
    match (simplified, traditional) {
        (true, true) => SCRIPT_MIXED,
        (false, true) => SCRIPT_TRADITIONAL,
        (true, false) => SCRIPT_SIMPLIFIED,
        (false, false) => SCRIPT_NEUTRAL,
    }
}

fn load_standard_char_freq(options: &Options) -> HashMap<char, u64> {
    let Some(source) = options
        .sources
        .iter()
        .find(|source| source.id == "ice.8105" || source.path.ends_with("8105.dict.yaml"))
    else {
        return HashMap::new();
    };
    let Ok(file) = File::open(&source.path) else {
        return HashMap::new();
    };
    let mut frequencies: HashMap<char, u64> = HashMap::new();
    for line in BufReader::new(file).lines().map_while(Result::ok) {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') || !trimmed.contains('\t') {
            continue;
        }
        let mut fields = trimmed.split('\t');
        let word = fields.next().unwrap_or("");
        let mut chars = word.chars();
        let Some(ch) = chars.next() else {
            continue;
        };
        if chars.next().is_some() {
            continue;
        }
        let Some(frequency) = fields
            .nth(1)
            .and_then(|value| value.trim().parse::<u64>().ok())
        else {
            continue;
        };
        let slot = frequencies.entry(ch).or_insert(0);
        if frequency > *slot {
            *slot = frequency;
        }
    }
    frequencies
}

/// 规范表外的字（繁体 / 异体）或规范表内字频极低的生僻字。
fn is_rare_char(ch: char) -> bool {
    match STANDARD_CHAR_FREQ.get() {
        Some(frequencies) if !frequencies.is_empty() => {
            frequencies.get(&ch).copied().unwrap_or(0) < 1000
        }
        _ => false,
    }
}

fn make_entry(
    source: &Source,
    word: String,
    reading: String,
    abbrev: String,
    raw_freq: u64,
    explicit_freq: bool,
    kind: u8,
) -> Option<Entry> {
    if !is_clean_word(&word, source.format != Format::RimeEn) || !is_clean_ascii_reading(&reading) {
        return None;
    }
    if abbrev.len() > MAX_ABBREV_BYTES {
        return None;
    }
    // 单字必须有真实字频才能占 tier1：朙月拼音的单字权重是「90.38%」这类
    // 逐读音百分比或干脆缺省，全部归一化后会齐刷刷落在 tier1 顶部，把
    // rime-ice 8105 的真实字频（著/注/珠/逐…）压到单字候选上限之外。
    // 这类单字降到 tier2 仍会编译进词库（默认 max-tier=2），只是排在
    // 有真实字频的单字之后；繁简转换后仍能覆盖繁体字形。
    let script = classify_script(&word);
    let mut tier = if source.tier == 1 && !explicit_freq && word.chars().count() == 1 {
        2
    } else {
        source.tier
    };
    // 朙月拼音不再是主词库：繁体/混排词条降为扩展层，保留简繁对照召回，
    // 但不再和 rime-ice 的简体常用词在 tier1 同场竞争。
    if source.id == "squirrel.luna"
        && matches!(script, SCRIPT_TRADITIONAL | SCRIPT_MIXED)
    {
        tier = tier.max(2);
    }
    // 只标记「Rime 词典 + 多字中文 + 没有真实词频」的条目：
    // 朙月拼音整个源都缺真实词频，属于兜底读音来源，全部按低置信处理；
    // 其它 Rime 源只标记含冷僻/异体字的条目，避免误伤缺少权重的常用词。
    let low_confidence = source.format == Format::Rime
        && !explicit_freq
        && word.chars().count() > 1
        && has_hanzi(&word)
        && (source.id == "squirrel.luna" || word.chars().any(is_rare_char));
    Some(Entry {
        word,
        reading,
        abbrev,
        raw_freq,
        explicit_freq,
        low_confidence,
        script,
        freq: 0,
        kind,
        tier,
        exact_only: source.format == Format::RimeAutoLiterary,
        source: source.id.clone(),
    })
}

fn parse_source(
    source: &Source,
    auto_table: Option<&HashMap<char, String>>,
) -> io::Result<ParseResult> {
    let file = File::open(&source.path)?;
    let reader = BufReader::with_capacity(1 << 16, file);
    let mut entries = Vec::new();
    let mut boosts = Vec::new();
    let mut rows = 0usize;

    for line in reader.lines() {
        let line = line?;
        let trimmed = line.trim();
        rows += 1;
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        // YAML 头结束符 `...` 不是文件结束（早期版本在这里 break 导致解析 0 条）。
        if trimmed == "---" || trimmed == "..." || trimmed.starts_with('-') {
            continue;
        }
        let fields: Vec<&str> = trimmed.split('\t').collect();
        if fields.len() < 2 {
            continue;
        }
        let word = fields[0].trim().to_string();
        let word_kind = kind_by_length(&word);
        let second = fields[1].trim();

        match source.format {
            Format::Tsv => {
                let reading = normalized_reading(second);
                let (raw_freq, explicit_freq) = parse_u64(fields.get(2));
                let kind = fields.get(3).map(|value| kind_from(value)).unwrap_or(0);
                let abbrev = fields
                    .get(4)
                    .map(|value| normalized_reading(value))
                    .unwrap_or_default();
                if let Some(entry) =
                    make_entry(source, word, reading, abbrev, raw_freq, explicit_freq, kind)
                {
                    entries.push(entry);
                }
            }
            Format::Rime => {
                // 词\t拼音（空格分隔）\t权重；无权重行默认 100。
                let (reading, abbrev) = rime_pinyin(second);
                let (raw_freq, explicit_freq) = parse_u64(fields.get(2));
                if let Some(entry) = make_entry(
                    source,
                    word,
                    reading,
                    abbrev,
                    raw_freq,
                    explicit_freq,
                    word_kind,
                ) {
                    entries.push(entry);
                }
            }
            Format::RimeEn => {
                // en.dict.yaml: 单词\t编码（通常就是单词本身）。
                let reading = normalized_reading(second);
                if word.len() <= 40
                    && word
                        .chars()
                        .next()
                        .map(|ch| ch.is_ascii_alphabetic())
                        .unwrap_or(false)
                    && !reading.is_empty()
                    && reading.len() > 1
                {
                    if let Some(entry) =
                        make_entry(source, word, reading, String::new(), 100, false, 1)
                    {
                        entries.push(entry);
                    }
                }
            }
            Format::RimePhrase => {
                // custom_phrase.txt: 词\t自定义编码\t权重；编码可非拼音（u / ig / sig）。
                let reading = normalized_reading(second);
                let (raw_freq, explicit_freq) = parse_u64(fields.get(2));
                if let Some(entry) = make_entry(
                    source,
                    word,
                    reading.clone(),
                    reading,
                    raw_freq,
                    explicit_freq,
                    word_kind,
                ) {
                    entries.push(entry);
                }
            }
            Format::RimeCnEn => {
                // cn_en.txt: 中英混输词\t拼音编码（Xguang / xshexian）。
                let reading = normalized_reading(second);
                if let Some(entry) = make_entry(
                    source,
                    word,
                    reading,
                    String::new(),
                    100,
                    false,
                    word_kind,
                ) {
                    entries.push(entry);
                }
            }
            Format::RimeFreq => {
                // essay.txt: 词\t权重，无注音。只做词频加权，不新增词条。
                let weight = second.parse::<u64>().unwrap_or(0);
                if has_hanzi(&word) && weight > 0 && is_clean_word(&word, true) {
                    boosts.push((word, weight));
                }
            }
            Format::RimeAuto | Format::RimeAutoLiterary => {
                // 无注音词表靠单字表逐字自动注音；文学句允许标点但不给标点注音。
                let table = match auto_table {
                    Some(value) => value,
                    None => continue,
                };
                let (raw_freq, explicit_freq) = match second.parse::<u64>() {
                    Ok(value) => (value, true),
                    Err(_) => (100, false),
                };
                if !is_clean_word(&word, true) {
                    continue;
                }
                let mut reading = String::new();
                let mut complete = true;
                for ch in word.chars() {
                    if let Some(syllable) = table.get(&ch) {
                        reading.push_str(syllable);
                    } else if ch.is_ascii_alphanumeric() {
                        reading.push(ch.to_ascii_lowercase());
                    } else if source.format == Format::RimeAutoLiterary
                        && "、，。！？；：、“”‘’—…·（）《》〈〉".contains(ch) {
                        continue;
                    } else {
                        complete = false;
                        break;
                    }
                }
                if !complete {
                    continue;
                }
                if let Some(entry) = make_entry(
                    source,
                    word,
                    reading,
                    String::new(),
                    raw_freq,
                    explicit_freq,
                    word_kind,
                ) {
                    entries.push(entry);
                }
            }
        }
    }
    Ok(ParseResult { entries, boosts, rows })
}

/// 每个源独立做 ln 词频压缩，再映射到互不重叠的 tier 频段。
/// 上游量纲差异极大（8105 有 17,648,808，ext 几乎全是 100），直接合并会
/// 让单字权重碾压 Durn 自建的 Prompt / 缩写 / 句子。
fn normalize_source(entries: &mut [Entry]) -> u64 {
    let max = entries.iter().map(|entry| entry.raw_freq).max().unwrap_or(1);
    let denominator = ((max.max(1) as f64) + 1.0).ln();
    // 单字多音字：上游字频表给的是「这个字」的总频，不是每个读音各自的频次；
    // 8105 对次要读音常用 0/1 占位（如 `绿 lu 1` 与 `绿 lv 245485` 并存）。
    // 若直接做 ln 压缩，占位值会被抬到 tier1 中段，让「绿」在 lu 的完全匹配里
    // 拿到远高于真实读音的权重；再叠加按「词」而非按读音的个人学习加成，
    // 甚至会挤进首屏。这里把低于同字最高读音千分之一的读音降到 tier3 并标记
    // 低置信：读音仍保留召回（排在候选末尾），但不再冒充常用读音参与首屏竞争。
    let mut best_single: HashMap<String, u64> = HashMap::new();
    for entry in entries.iter() {
        if entry.explicit_freq && entry.word.chars().count() == 1 && has_hanzi(&entry.word) {
            let slot = best_single.entry(entry.word.clone()).or_insert(0);
            *slot = (*slot).max(entry.raw_freq);
        }
    }
    for entry in entries {
        // 文学源内所有原始权重相同，不能让 ln 归一化把它们统一抬到 tier2 顶格。
        if entry.exact_only {
            entry.freq = 10_000;
            continue;
        }
        if entry.explicit_freq && entry.word.chars().count() == 1 {
            if let Some(best) = best_single.get(&entry.word) {
                if *best >= 1000 && entry.raw_freq.saturating_mul(1000) < *best {
                    entry.tier = 3;
                    entry.low_confidence = true;
                }
            }
        }
        let mut ratio = if denominator > 0.0 {
            (((entry.raw_freq as f64) + 1.0).ln() / denominator)
                .min(1.0)
                .powf(0.65)
        } else {
            0.0
        };
        // 缺省/百分比权重（朙月拼音的 90.38% 或干脆没有第三列）不是语料词频。
        // 它们会全部落在源内最大值上，若直接归一化就会把整个源的词顶到 tier1
        // 频段上限（900k）。历史版本只压到 0.75，等价于固定 700k，仍与真实
        // 高频词（关键 849k / 管件 754k）同场竞争，导致「筦鍵」这类冷僻异体
        // 词排到「管见 608k」之前。这里把无真实词频的多字词压到本 tier 频段
        // 的最低 10%（tier1 约 100k~160k），低于本层真实词频词、又高于下一层，
        // 既保留召回，也不再用默认权重冒充高频。
        // 单字已按真实字频降级到 tier2，保持原有 0.75 比例不动。
        if !entry.explicit_freq {
            ratio = ratio.min(0.75);
        }
        let (base, span): (u32, u32) = match entry.tier {
            // tier0 只比 tier1 上限（900k）高约 6%，整段落在 1.03M~1.05M：
            // 既保证 Durn 自有词稳定压过基础语料，又让「tier0 常用词 ↔ tier1
            // 常用词」保持在同一词频量级（<1.4×）。旧值 1M~10M 把 tier0 顶到
            // 千万级，静态词频主导门禁会据此永久禁止同义常用词被点击提升
            // （shishi 实时 9.8M 压住事实/实施 848k 的根因）。
            0 => (950_000, 100_000),
            1 => (100_000, 800_000),
            2 => (10_000, 80_000),
            _ => (1_000, 8_000),
        };
        let effective_span = if entry.low_confidence {
            span / 10
        } else {
            span
        };
        entry.freq = base + (ratio * effective_span as f64).round() as u32;
    }
    max
}

fn build_auto_table(entries: &[Entry]) -> HashMap<char, String> {
    let mut best: HashMap<char, (String, u64)> = HashMap::new();
    for entry in entries {
        if !has_hanzi(&entry.word) || entry.word.chars().count() != 1 || entry.reading.is_empty() {
            continue;
        }
        let ch = entry.word.chars().next().unwrap();
        let replace = match best.get(&ch) {
            Some((_, freq)) => entry.raw_freq > *freq,
            None => true,
        };
        if replace {
            best.insert(ch, (entry.reading.clone(), entry.raw_freq));
        }
    }
    best.into_iter().map(|(ch, (reading, _))| (ch, reading)).collect()
}

fn append_pool(pool: &mut Vec<u8>, value: &str) -> (u32, u16) {
    let offset = pool.len() as u32;
    let bytes = value.as_bytes();
    let length = std::cmp::min(bytes.len(), u16::MAX as usize) as u16;
    pool.extend_from_slice(&bytes[..length as usize]);
    (offset, length)
}

/// 字符串池去重：同一个单词 / 读音 / 简拼只存一份。
/// DDB 记录里是 (offset, length)，共享同一段字节对读取侧完全透明；
/// 因此这是纯体积优化，不改变任何词条、权重或排序。
struct PoolInterner {
    /// FNV-1a 哈希 → 已写入的 (offset, length)。哈希冲突时逐字节复核。
    table: HashMap<u64, Vec<(u32, u16)>>,
}

impl PoolInterner {
    fn new() -> PoolInterner {
        PoolInterner { table: HashMap::new() }
    }

    fn intern(&mut self, pool: &mut Vec<u8>, value: &str) -> (u32, u16) {
        let bytes = value.as_bytes();
        let hash = fnv1a(bytes);
        if let Some(candidates) = self.table.get(&hash) {
            for &(offset, length) in candidates {
                let start = offset as usize;
                let end = start + length as usize;
                if pool[start..end] == *bytes {
                    return (offset, length);
                }
            }
        }
        let slot = append_pool(pool, value);
        self.table.entry(hash).or_default().push(slot);
        slot
    }
}

fn fnv1a(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 14_695_981_039_346_656_037;
    for byte in bytes {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(1_099_511_628_211);
    }
    hash
}

fn json_escape(value: &str) -> String {
    value
        .replace('\\', "\\\\")
        .replace('"', "\\\"")
        .replace('\n', "\\n")
        .replace('\t', "\\t")
}

fn write_stats(
    path: &str,
    stats: &[SourceStat],
    total: usize,
    tier_counts: &[usize; 4],
    script_counts: &[usize; 4],
    audit: &AuditStats,
    file_bytes: u64,
) -> io::Result<()> {
    let mut json = String::from("{\n  \"schema\": \"durn-lexicon-sources/v1\",\n  \"sources\": [\n");
    for (index, stat) in stats.iter().enumerate() {
        json.push_str(&format!(
            "    {{\"id\":\"{}\",\"project\":\"{}\",\"license\":\"{}\",\"format\":\"{}\",\"tier\":{},\"path\":\"{}\",\"rows\":{},\"accepted\":{},\"contributed\":{},\"maxRawFreq\":{}}}{}\n",
            json_escape(&stat.source.id),
            json_escape(&stat.source.project),
            json_escape(&stat.source.license),
            stat.source.format.name(),
            stat.source.tier,
            json_escape(&stat.source.path),
            stat.rows,
            stat.accepted,
            stat.contributed,
            stat.max_raw_freq,
            if index + 1 == stats.len() { "" } else { "," }
        ));
    }
    let duplicate_ratio = if audit.raw_accepted > 0 {
        audit.duplicates_removed as f64 / audit.raw_accepted as f64
    } else {
        0.0
    };
    let saved = audit.string_bytes.saturating_sub(audit.written_bytes);
    let saved_ratio = if audit.string_bytes > 0 {
        saved as f64 / audit.string_bytes as f64
    } else {
        0.0
    };
    json.push_str(&format!(
        "  ],\n  \"totalEntries\": {},\n  \"tierEntries\": [{}, {}, {}, {}],\n  \"scriptEntries\": {{\"neutral\":{},\"simplified\":{},\"traditional\":{},\"mixed\":{}}},\n  \"dedup\": {{\"entriesParsed\":{},\"entriesKept\":{},\"duplicatesRemoved\":{},\"duplicateRatio\":{:.6},\"distinctWords\":{},\"multiReadingWords\":{},\"extraReadingEntries\":{}}},\n  \"pool\": {{\"stringBytes\":{},\"uniqueBytes\":{},\"writtenBytes\":{},\"savedBytes\":{},\"savedRatio\":{:.6},\"entryRecordBytes\":{},\"fileBytes\":{}}},\n  \"licenseNotice\": \"GPL-3.0 / CC-BY-SA-4.0 / MIT / Apache-2.0 义务见 reports/LEXICON_SOURCES.md\"\n}}\n",
        total, tier_counts[0], tier_counts[1], tier_counts[2], tier_counts[3],
        script_counts[0], script_counts[1], script_counts[2], script_counts[3],
        audit.raw_accepted,
        total,
        audit.duplicates_removed,
        duplicate_ratio,
        audit.distinct_words,
        audit.multi_reading_words,
        total.saturating_sub(audit.distinct_words),
        audit.string_bytes,
        audit.unique_bytes,
        audit.written_bytes,
        saved,
        saved_ratio,
        total.saturating_mul(ENTRY_SIZE),
        file_bytes
    ));
    if let Some(parent) = Path::new(path).parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(path, json)
}

fn compile(options: &Options) -> Result<(Vec<Entry>, Vec<SourceStat>), String> {
    let mut stats: Vec<SourceStat> = Vec::new();
    let mut all: Vec<Entry> = Vec::new();
    let mut boosts: Vec<(String, u64)> = Vec::new();
    let _ = STANDARD_CHAR_FREQ.set(load_standard_char_freq(options));
    let _ = SCRIPT_MAP.set(load_script_map(&options.root));

    // 阶段 1：解析所有「自带注音」的源，同时收集词频加权项。
    let mut deferred: Vec<Source> = Vec::new();
    for source in &options.sources {
        if matches!(source.format, Format::RimeAuto | Format::RimeAutoLiterary) {
            deferred.push(source.clone());
            stats.push(SourceStat {
                source: source.clone(),
                rows: 0,
                accepted: 0,
                contributed: 0,
                max_raw_freq: 0,
            });
            continue;
        }
        if !Path::new(&source.path).is_file() {
            eprintln!("[durn-dictc] 警告：源不存在，跳过 {}", source.path);
            stats.push(SourceStat {
                source: source.clone(),
                rows: 0,
                accepted: 0,
                contributed: 0,
                max_raw_freq: 0,
            });
            continue;
        }
        let parsed = parse_source(source, None)
            .map_err(|error| format!("读取 {} 失败: {}", source.path, error))?;
        let mut entries = parsed.entries;
        boosts.extend(parsed.boosts.clone());
        let max = normalize_source(&mut entries);
        let accepted = entries.len();
        stats.push(SourceStat {
            source: source.clone(),
            rows: parsed.rows,
            accepted,
            contributed: 0,
            max_raw_freq: max,
        });
        all.append(&mut entries);
        println!(
            "[durn-dictc] {:>18} tier={} {:>8} 行 → {:>8} 条  ({})",
            source.id, source.tier, parsed.rows, accepted, source.format.name()
        );
    }

    // 阶段 2：用阶段 1 的单字注音表给无注音大词库自动注音。
    let auto_table = build_auto_table(&all);
    println!("[durn-dictc] 自动注音表：{} 个单字读音", auto_table.len());
    for source in &deferred {
        if !Path::new(&source.path).is_file() {
            eprintln!("[durn-dictc] 警告：源不存在，跳过 {}", source.path);
            continue;
        }
        let parsed = parse_source(source, Some(&auto_table))
            .map_err(|error| format!("读取 {} 失败: {}", source.path, error))?;
        let mut entries = parsed.entries;
        let max = normalize_source(&mut entries);
        let accepted = entries.len();
        if let Some(stat) = stats.iter_mut().find(|s| s.source.id == source.id) {
            stat.rows = parsed.rows;
            stat.accepted = accepted;
            stat.max_raw_freq = max;
        }
        all.append(&mut entries);
        println!(
            "[durn-dictc] {:>18} tier={} {:>8} 行 → {:>8} 条  (自动注音)",
            source.id, source.tier, parsed.rows, accepted
        );
    }

    // 阶段 3：八股文词频只给已有词条加成，并限定在 tier 频段内。
    if !boosts.is_empty() {
        let mut boost_map: HashMap<String, u64> = HashMap::new();
        for (word, weight) in boosts {
            let slot = boost_map.entry(word).or_insert(0);
            *slot = (*slot).max(weight);
        }
        let max_boost = boost_map.values().copied().max().unwrap_or(1) as f64;
        let mut boosted = 0usize;
        for entry in &mut all {
            if let Some(weight) = boost_map.get(&entry.word) {
                let ratio = ((*weight as f64 + 1.0).ln() / (max_boost + 1.0).ln()).min(1.0);
                let ceiling = match entry.tier {
                    0 => 100_000,
                    1 => 800_000,
                    2 => 80_000,
                    _ => 8_000,
                };
                entry.freq += (ratio * (ceiling as f64 * 0.15)).round() as u32;
                boosted += 1;
            }
        }
        println!("[durn-dictc] 八股文词频加权命中 {} 条", boosted);
    }

    if all.is_empty() {
        return Err("词库为空：没有可编译的词条（检查 --max-tier 与源路径）".to_string());
    }

    // 阶段 4：高 tier 优先、同 tier 高频优先去重；再按 reading 排序供 C++ 二分。
    let raw_accepted: usize = stats.iter().map(|stat| stat.accepted).sum();
    all.sort_by(|a, b| {
        a.tier
            .cmp(&b.tier)
            // 同层去重优先保留「有明确数值权重」的源：rime-ice 是真实语料
            // 词频，朙月拼音的多字词大量没有第三列、单字还混有 90.38% 这类
            // 百分比。否则 luna 的缺省权重会把 rime-ice 的真实低频（如
            // 泫然 99）顶掉，冷僻词反而继承 tier1 的高位。
            .then_with(|| b.explicit_freq.cmp(&a.explicit_freq))
            .then_with(|| b.freq.cmp(&a.freq))
            .then_with(|| a.reading.cmp(&b.reading))
            .then_with(|| a.word.cmp(&b.word))
    });
    let mut seen: HashSet<(String, String)> = HashSet::with_capacity(all.len());
    all.retain(|entry| seen.insert((entry.reading.clone(), entry.word.clone())));
    all.sort_by(|a, b| {
        a.reading
            .cmp(&b.reading)
            .then_with(|| b.freq.cmp(&a.freq))
            .then_with(|| a.word.cmp(&b.word))
    });

    // 统计每个源最终贡献（去重后）。
    let mut contribution: HashMap<String, usize> = HashMap::new();
    for entry in &all {
        *contribution.entry(entry.source.clone()).or_insert(0) += 1;
    }
    for stat in &mut stats {
        stat.contributed = *contribution.get(&stat.source.id).unwrap_or(&0);
    }

    // 去重审计：重复词条、同词多读音、字符串池体积。数字写进 stats JSON，
    // 让「要不要裁剪」有可复核依据，而不是靠体感。
    let mut word_readings: HashMap<&str, u32> = HashMap::with_capacity(all.len());
    let mut distinct_words: HashSet<&str> = HashSet::with_capacity(all.len());
    let mut distinct_readings: HashSet<&str> = HashSet::with_capacity(all.len());
    let mut distinct_abbrevs: HashSet<&str> = HashSet::new();
    let mut string_bytes: u64 = 0;
    for entry in &all {
        *word_readings.entry(entry.word.as_str()).or_insert(0) += 1;
        distinct_words.insert(entry.word.as_str());
        distinct_readings.insert(entry.reading.as_str());
        if !entry.abbrev.is_empty() {
            distinct_abbrevs.insert(entry.abbrev.as_str());
        }
        string_bytes += (entry.word.len() + entry.reading.len() + entry.abbrev.len()) as u64;
    }
    let multi_reading_words = word_readings.values().filter(|count| **count > 1).count();
    let distinct_word_count = distinct_words.len();
    let unique_bytes: u64 = distinct_words
        .iter()
        .map(|word| word.len() as u64)
        .chain(distinct_readings.iter().map(|reading| reading.len() as u64))
        .chain(distinct_abbrevs.iter().map(|abbrev| abbrev.len() as u64))
        .sum();
    drop(word_readings);
    drop(distinct_words);
    drop(distinct_readings);
    drop(distinct_abbrevs);

    // 阶段 5：写 DDB v1。record[29] = flags = tier，C++ 侧据此控制索引密度。
    // 字符串池做 interning：同一单词 / 读音 / 简拼共享一段字节。读取侧只认
    // (offset, length)，所以体积下降但词条、权重与排序完全不变。
    let mut pool: Vec<u8> = Vec::with_capacity(all.len() * 12);
    let mut interner = PoolInterner::new();
    let mut records: Vec<[u8; ENTRY_SIZE]> = Vec::with_capacity(all.len());
    for entry in &all {
        let (word_off, word_len) = interner.intern(&mut pool, &entry.word);
        let (reading_off, reading_len) = interner.intern(&mut pool, &entry.reading);
        let (abbrev_off, abbrev_len) = interner.intern(&mut pool, &entry.abbrev);
        let mut record = [0u8; ENTRY_SIZE];
        record[0..4].copy_from_slice(&word_off.to_le_bytes());
        record[4..6].copy_from_slice(&word_len.to_le_bytes());
        record[8..12].copy_from_slice(&reading_off.to_le_bytes());
        record[12..14].copy_from_slice(&reading_len.to_le_bytes());
        record[16..20].copy_from_slice(&abbrev_off.to_le_bytes());
        record[20..22].copy_from_slice(&abbrev_len.to_le_bytes());
        record[24..28].copy_from_slice(&entry.freq.to_le_bytes());
        record[28] = entry.kind;
        // record[29]：低两位 tier；0x80 仅整串精确召回；0x40 无真实词频；
        // 0x30（bit4-5）简繁属性：0=中性 1=简体 2=繁体 3=混排。
        record[29] = entry.tier
            | if entry.exact_only { 0x80 } else { 0 }
            | if entry.low_confidence { 0x40 } else { 0 }
            | (entry.script << 4);
        records.push(record);
    }

    let mut output: Vec<u8> = Vec::with_capacity(HEADER_SIZE + records.len() * ENTRY_SIZE + pool.len());
    output.extend_from_slice(MAGIC);
    output.extend_from_slice(&VERSION.to_le_bytes());
    output.extend_from_slice(&(records.len() as u32).to_le_bytes());
    output.extend_from_slice(&(pool.len() as u32).to_le_bytes());
    output.extend_from_slice(&0u32.to_le_bytes());
    for record in &records {
        output.extend_from_slice(record);
    }
    output.extend_from_slice(&pool);

    if let Some(parent) = Path::new(&options.output).parent() {
        fs::create_dir_all(parent).map_err(|error| format!("创建输出目录失败: {}", error))?;
    }
    let mut file = File::create(&options.output)
        .map_err(|error| format!("写入 {} 失败: {}", options.output, error))?;
    file.write_all(&output)
        .map_err(|error| format!("写 DDB 失败: {}", error))?;
    drop(file);

    if options.verify {
        verify(&options.output, records.len(), pool.len())?;
    }
    if let Some(stats_path) = &options.stats_json {
        let mut tier_counts = [0usize; 4];
        let mut script_counts = [0usize; 4];
        for entry in &all {
            tier_counts[entry.tier.min(3) as usize] += 1;
            script_counts[entry.script.min(3) as usize] += 1;
        }
        let audit = AuditStats {
            raw_accepted,
            duplicates_removed: raw_accepted.saturating_sub(all.len()),
            distinct_words: distinct_word_count,
            multi_reading_words,
            string_bytes,
            unique_bytes,
            written_bytes: pool.len() as u64,
        };
        let file_bytes = fs::metadata(&options.output).map(|meta| meta.len()).unwrap_or(0);
        write_stats(stats_path, &stats, all.len(), &tier_counts, &script_counts, &audit, file_bytes)
            .map_err(|error| format!("写来源统计失败: {}", error))?;
    }
    Ok((all, stats))
}

fn read_u32(bytes: &[u8]) -> u32 {
    u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]])
}

fn read_u16(bytes: &[u8]) -> u16 {
    u16::from_le_bytes([bytes[0], bytes[1]])
}

fn verify(path: &str, expected_count: usize, expected_pool: usize) -> Result<(), String> {
    let mut file = File::open(path).map_err(|error| format!("verify 打开失败: {}", error))?;
    let mut data = Vec::new();
    file.read_to_end(&mut data)
        .map_err(|error| format!("verify 读取失败: {}", error))?;
    if data.len() < HEADER_SIZE || &data[0..8] != MAGIC {
        return Err("verify 失败：magic 不匹配".to_string());
    }
    if read_u32(&data[8..12]) != VERSION {
        return Err("verify 失败：版本不匹配".to_string());
    }
    let count = read_u32(&data[12..16]) as usize;
    let pool_size = read_u32(&data[16..20]) as usize;
    if count != expected_count || pool_size != expected_pool {
        return Err("verify 失败：条目数或字符串池大小不一致".to_string());
    }
    let pool_start = HEADER_SIZE + count * ENTRY_SIZE;
    if data.len() != pool_start + pool_size {
        return Err("verify 失败：文件长度不符".to_string());
    }
    for index in 0..count {
        let record = &data[HEADER_SIZE + index * ENTRY_SIZE..HEADER_SIZE + (index + 1) * ENTRY_SIZE];
        for (offset_at, length_at) in [(0usize, 4usize), (8, 12), (16, 20)] {
            let offset = read_u32(&record[offset_at..offset_at + 4]) as usize;
            let length = read_u16(&record[length_at..length_at + 2]) as usize;
            if offset + length > pool_size {
                return Err(format!("verify 失败：第 {} 条字符串越界", index));
            }
        }
    }
    println!("[durn-dictc] verify OK: {} 条，字符串池 {} 字节", count, pool_size);
    Ok(())
}

fn main() {
    let options = match parse_args() {
        Ok(value) => value,
        Err(message) => {
            eprintln!("{}", message);
            std::process::exit(2);
        }
    };
    let started = Instant::now();
    let (entries, stats) = match compile(&options) {
        Ok(value) => value,
        Err(message) => {
            eprintln!("[durn-dictc] 编译失败: {}", message);
            std::process::exit(1);
        }
    };
    let size = fs::metadata(&options.output).map(|meta| meta.len()).unwrap_or(0);
    let mut by_kind = [0usize; 5];
    let mut with_abbrev = 0usize;
    let mut by_tier = [0usize; 4];
    let mut by_script = [0usize; 4];
    for entry in &entries {
        by_kind[entry.kind as usize] += 1;
        by_tier[entry.tier.min(3) as usize] += 1;
        by_script[entry.script.min(3) as usize] += 1;
        if !entry.abbrev.is_empty() {
            with_abbrev += 1;
        }
    }
    let loaded = stats.iter().filter(|stat| stat.rows > 0).count();
    println!(
        "[durn-dictc] 合并 {}/{} 个源 → {} 条 -> {} ({:.2} MB, {:?})",
        loaded,
        stats.len(),
        entries.len(),
        options.output,
        size as f64 / 1_048_576.0,
        started.elapsed()
    );
    if loaded < stats.len() {
        eprintln!(
            "[durn-dictc] 警告：{} 个源未读取，默认语料不完整。请先运行 scripts/fetch-lexicons.sh，或用 DURN_LEXICON_DIR 指向 rime-ice 配置目录",
            stats.len() - loaded
        );
    }
    println!(
        "[durn-dictc] tier0={} tier1={} tier2={} tier3={} · 中性={} 简体={} 繁体={} 混排={} · text={} word={} phrase={} sentence={} prompt={} · 显式简拼={}",
        by_tier[0], by_tier[1], by_tier[2], by_tier[3],
        by_script[0], by_script[1], by_script[2], by_script[3],
        by_kind[0], by_kind[1], by_kind[2], by_kind[3], by_kind[4], with_abbrev
    );
    println!(
        "[durn-dictc] 样例: {} / {} / {}",
        entries.first().map(|e| format!("{}:{}", e.reading, e.word)).unwrap_or_default(),
        entries.get(entries.len() / 2).map(|e| format!("{}:{}", e.reading, e.word)).unwrap_or_default(),
        entries.last().map(|e| format!("{}:{}", e.reading, e.word)).unwrap_or_default()
    );
}
