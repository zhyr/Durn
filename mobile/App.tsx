/**
 * 启椟 Durn 移动端入口。
 * 导航骨架（占位页）+ 设备身份（走原生桥接，证明安全存储端到端可用）+
 * 设备页启动 Bonjour/NSD 发现并列出对端。协议/加密/传输全在原生层，UI 只调桥接。
 */

import React, { useEffect, useRef, useState, useCallback } from 'react';
import {
  StatusBar,
  StyleSheet,
  View,
  Text,
  TextInput,
  TouchableOpacity,
  ScrollView,
  Switch,
  PermissionsAndroid,
  NativeModules,
  DeviceEventEmitter,
  EmitterSubscription,
  Linking,
  AppState,
  useColorScheme,
} from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import { makeTheme, resolveDark, type AppearanceMode, type DurnTheme } from './src/theme';
import {
  eventKindLabel,
  formatLogTime,
  groupSyncLogByDay,
  resultLabel,
  type SyncLogEntry,
} from './src/syncLog';

type ScreenId =
  | 'home'
  | 'devices'
  | 'corpus'
  | 'keyboard'
  | 'policy'
  | 'voice'
  | 'recorder'
  | 'airdrop'
  | 'clipboard'
  | 'models';

interface DeviceIdentity {
  deviceID: string;
  pairCode: string;
  pairDigest: string;
  deviceName: string;
  hardwareModel: string;
  publicKey: string;
}

interface Peer {
  key: string;
  deviceID: string;
  name: string;
  displayName: string;
  endpoint: string;
  model: string | null;
  pairDigest: string | null;
}

interface PairedDevice {
  deviceID: string;
  name: string;
  model: string | null;
  pairDigest: string;
  trusted: boolean;
  lastSeen: number;
}

interface SyncStatus {
  onlinePairedCount: number;
  totalRecords: number;
  counts: Record<string, number>;
  lastSyncAt: number;
  lastSyncMessage: string;
  conflictCount: number;
  autoSync: boolean;
  receiveConfirmation: boolean;
  pendingSyncPeer: string;
  pendingSyncCount: number;
}

interface CorpusItem {
  id: string;
  scope: string;
  title: string;
  preview: string;
  triggerCode: string | null;
  updatedAt: number;
  deviceID: string;
}

interface ImeStatus {
  enabled: boolean;
  selected: boolean;
  selectedId: string;
}

/** 键盘按键反馈偏好（与 IME 共用 durn_ime SharedPreferences）。 */
interface KeyFeedbackPrefs {
  keySound: boolean;
  keyHaptic: boolean;
}

/** 输入行为偏好。 */
interface InputPrefs {
  chinesePunctuation: boolean;
}

/** 「策略」页：近键纠错 / 主动纠错（与 IME 共用 durn_ime 偏好）。 */
interface CorrectionPrefs {
  nearKeyCorrection: boolean;
  proactiveCorrection: boolean;
}

interface AppInfo {
  versionName: string;
  versionCode: number;
}

const DurnIme = NativeModules.DurnIme as {
  getStatus(): Promise<ImeStatus>;
  getKeyFeedback(): Promise<KeyFeedbackPrefs>;
  setKeySound(enabled: boolean): void;
  setKeyHaptic(enabled: boolean): void;
  getInputPrefs(): Promise<InputPrefs>;
  setChinesePunctuation(enabled: boolean): void;
  getCorrectionPrefs(): Promise<CorrectionPrefs>;
  setNearKeyCorrection(enabled: boolean): void;
  setProactiveCorrection(enabled: boolean): void;
  getAppearance(): Promise<{ mode: string }>;
  setAppearance(mode: string): void;
  getAppInfo(): Promise<AppInfo>;
  openSettings(): void;
  showPicker(): void;
};

/**
 * 社区入口地址：正式社区地址，替换时只改这一处。
 */
const COMMUNITY_URL = 'https://haxitag.com/community/durn';

/** 外观偏好可能来自旧版本或被手动改坏：只接受三态，其余一律回落到「跟随系统」。 */
function normalizeAppearance(mode: string | null | undefined): AppearanceMode {
  return mode === 'light' || mode === 'dark' ? mode : 'system';
}

interface AsrStatus {
  modelReady: boolean;
  modelDetail: string;
  modelProgress: number;
  recording: boolean;
  processing: boolean;
  detail: string;
  permissionGranted: boolean;
  modelDir: string;
  modelId: string;
  modelEnabled: boolean;
  modelDownloadedBytes: number;
  modelTotalBytes: number;
}

interface AsrResult {
  transcript: string;
  asrStatus: string;
  audioPath: string;
  durationMs: number;
  elapsedMs: number;
}

interface RecorderNote {
  id: string;
  title: string;
  createdAt: number;
  duration: number;
  audioFileName: string;
  transcript: string;
  asrStatus: string;
  sourceDeviceID: string | null;
  hasAudio: boolean;
}

interface ClipboardEntry {
  id: string;
  text: string;
  source: string;
  updatedAt: number;
}

interface ClipboardState {
  autoSync: boolean;
  entries: ClipboardEntry[];
  pendingText: string;
  pendingPeer: string;
}

interface AirTarget {
  deviceID: string;
  name: string;
  model: string | null;
  channel: string;
  peerKey: string;
}

interface AirPickedFile {
  name: string;
  size: number;
  path: string;
}

/** 隔空传送一次最多同时发送的文件数。 */
const MAX_AIR_FILES = 5;

interface AirState {
  sendingName: string;
  sentChunks: number;
  totalChunks: number;
  pendingFileName: string;
  pendingFileSize: number;
  pendingFrom: string;
}

const DurnAsr = NativeModules.DurnAsr as {
  getStatus(): Promise<AsrStatus>;
  ensureModel(): Promise<string>;
  setModelEnabled(enabled: boolean): Promise<string>;
  deleteModel(): Promise<string>;
  startRecording(noteId: string): Promise<string>;
  stopRecording(): Promise<AsrResult>;
  cancelRecording(): void;
  transcribeWav(path: string): Promise<AsrResult>;
};

const DurnSync = NativeModules.DurnSync as {
  getDeviceIdentity(): Promise<DeviceIdentity>;
  start(): void;
  stop(): void;
  startDiscovery(): void;
  stopDiscovery(): void;
  getPairedDevices(): Promise<PairedDevice[]>;
  unpair(deviceID: string): Promise<string>;
  getSyncLog(): Promise<SyncLogEntry[]>;
  pair(peerKey: string, code: string): Promise<string>;
  sendPing(deviceID: string): Promise<boolean>;
  sendBadAuthProbe(deviceID: string): Promise<boolean>;
  sendFrame(endpoint: string, json: string): Promise<boolean>;
  syncNow(): Promise<string>;
  getSyncStatus(): Promise<SyncStatus>;
  setAutoSync(enabled: boolean): void;
  setReceiveConfirmation(enabled: boolean): void;
  confirmPendingSync(accept: boolean): Promise<string>;
  listCorpus(scope: string | null, limit: number): Promise<CorpusItem[]>;
  addPhrase(title: string, content: string, triggerCode: string | null): Promise<string>;
  updatePhrase(
    id: string,
    title: string,
    content: string,
    triggerCode: string | null,
  ): Promise<boolean>;
  listRecorderNotes(): Promise<RecorderNote[]>;
  saveRecorderNote(
    id: string,
    title: string,
    durationSeconds: number,
    audioFileName: string,
    transcript: string,
    asrStatus: string,
  ): Promise<string>;
  updateRecorderTranscript(id: string, transcript: string): Promise<boolean>;
  playRecorderAudio(id: string): Promise<boolean>;
  stopRecorderAudio(): void;
  getClipboardState(): Promise<ClipboardState>;
  setClipboardAutoSync(enabled: boolean): void;
  copyClipboard(text: string): void;
  copyPairCode(code: string): Promise<string>;
  sendClipboard(text: string, deviceID: string | null): Promise<string>;
  deleteClipboardEntry(id: string): Promise<string>;
  confirmPendingTransfer(accept: boolean): Promise<string>;
  listAirTargets(): Promise<AirTarget[]>;
  getAirState(): Promise<AirState>;
  sendAirText(text: string, deviceID: string | null): Promise<string>;
  sendAirFile(path: string, deviceID: string | null): Promise<string>;
  confirmPendingFile(accept: boolean): Promise<string>;
  pickFile(): Promise<AirPickedFile[] | null>;
};

/** 外观三态的展示顺序：跟随系统在最左，符合「默认项优先」的阅读习惯。 */
const APPEARANCE_OPTIONS: { mode: AppearanceMode; label: string }[] = [
  { mode: 'system', label: '跟随系统' },
  { mode: 'light', label: '浅色' },
  { mode: 'dark', label: '深色' },
];

const PAGES: { id: ScreenId; title: string; desc: string }[] = [
  { id: 'devices', title: '设备与配对', desc: 'Bonjour 发现 · 绑定 · 在线状态' },
  { id: 'corpus', title: '语料同步', desc: '词典 · 短语 · 个性化数据' },
  { id: 'keyboard', title: '键盘设置', desc: '拼音 · 短语 · 中英切换' },
  { id: 'policy', title: '策略', desc: '近键纠错 · 主动纠错' },
  { id: 'voice', title: '语音输入', desc: '本地 ASR · 模型管理' },
  { id: 'recorder', title: 'AI 录音笔', desc: '录音转写 · 跨端同步' },
  { id: 'airdrop', title: '隔空传送', desc: '文件 / 文本 · 临时连接码' },
  { id: 'clipboard', title: '剪贴板历史', desc: '双向同步 · 历史列表' },
  { id: 'models', title: '模型管理', desc: '本地模型下载与状态' },
];

export default function App() {
  const scheme = useColorScheme();
  // 外观三态与键盘共用 durn_ime 偏好：读不到时按「跟随系统」，与出厂默认一致。
  const [appearanceMode, setAppearanceMode] = useState<AppearanceMode>('system');
  const dark = resolveDark(appearanceMode, scheme === 'dark');
  const theme = makeTheme(dark);
  const [stack, setStack] = useState<ScreenId[]>(['home']);
  const current = stack[stack.length - 1];

  useEffect(() => {
    DurnIme.getAppearance()
      .then(a => setAppearanceMode(normalizeAppearance(a.mode)))
      .catch(() => {});
  }, []);

  const changeAppearance = useCallback((mode: AppearanceMode) => {
    setAppearanceMode(mode);
    DurnIme.setAppearance(mode);
  }, []);

  // 协调器由进程（输入法服务 DurnSyncHost）托管，页面只负责确保它已启动。
  // 之前这里在 unmount 时调 DurnSync.stop()，页面关闭就把广播 / 监听一起拆掉，
  // 还顺手清掉「用户开启过同步」的持久化意图——手机回到后台后桌面端再也发现不到它。
  useEffect(() => {
    DurnSync.start();
  }, []);

  const navigate = useCallback((s: ScreenId) => setStack(st => [...st, s]), []);
  const goBack = useCallback(
    () => setStack(st => (st.length > 1 ? st.slice(0, -1) : st)),
    [],
  );

  // 输入法「设置」按钮通过 durn://keyboard 深链直达键盘设置页。
  useEffect(() => {
    const handle = (url: string | null) => {
      if (!url) return;
      if (url.startsWith('durn://keyboard')) {
        setStack(['home', 'keyboard']);
      }
    };
    Linking.getInitialURL().then(handle);
    const sub = Linking.addEventListener('url', e => handle(e.url));
    return () => sub.remove();
  }, []);

  return (
    <SafeAreaProvider>
      <StatusBar
        barStyle={dark ? 'light-content' : 'dark-content'}
        backgroundColor={theme.bg}
      />
      <SafeAreaView style={[styles.root, { backgroundColor: theme.bg }]}>
        {current === 'home' ? (
          <HomeScreen theme={theme} onNavigate={navigate} />
        ) : current === 'devices' ? (
          <DevicesScreen theme={theme} onBack={goBack} />
        ) : current === 'corpus' ? (
          <CorpusScreen theme={theme} onBack={goBack} />
        ) : current === 'keyboard' ? (
          <KeyboardScreen
            theme={theme}
            appearanceMode={appearanceMode}
            onChangeAppearance={changeAppearance}
            onBack={goBack}
            onNavigate={navigate}
          />
        ) : current === 'policy' ? (
          <PolicyScreen theme={theme} onBack={goBack} />
        ) : current === 'voice' ? (
          <VoiceScreen theme={theme} onBack={goBack} />
        ) : current === 'recorder' ? (
          <RecorderScreen theme={theme} onBack={goBack} />
        ) : current === 'clipboard' ? (
          <ClipboardScreen theme={theme} onBack={goBack} />
        ) : current === 'airdrop' ? (
          <AirTransferScreen theme={theme} onBack={goBack} />
        ) : current === 'models' ? (
          <ModelScreen theme={theme} onBack={goBack} />
        ) : (
          <PlaceholderScreen theme={theme} screen={current} onBack={goBack} />
        )}
      </SafeAreaView>
    </SafeAreaProvider>
  );
}

function Header({
  theme,
  title,
  onBack,
}: {
  theme: DurnTheme;
  title: string;
  onBack?: () => void;
}) {
  return (
    <View style={[styles.header, { borderBottomColor: theme.border }]}>
      {onBack ? (
        <TouchableOpacity onPress={onBack} style={styles.backBtn}>
          <Text style={[styles.backText, { color: theme.primary }]}>‹ 返回</Text>
        </TouchableOpacity>
      ) : null}
      <Text style={[styles.headerTitle, { color: theme.text }]}>{title}</Text>
    </View>
  );
}

function HomeScreen({
  theme,
  onNavigate,
}: {
  theme: DurnTheme;
  onNavigate: (s: ScreenId) => void;
}) {
  const [identity, setIdentity] = useState<DeviceIdentity | null>(null);

  useEffect(() => {
    DurnSync.getDeviceIdentity()
      .then(setIdentity)
      .catch(err => console.warn('getDeviceIdentity failed', err));
  }, []);

  const [pairCopyNotice, setPairCopyNotice] = useState('');
  const pairCopyTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(
    () => () => {
      if (pairCopyTimer.current) clearTimeout(pairCopyTimer.current);
    },
    [],
  );

  const copyPairCode = () => {
    if (!identity) return;
    DurnSync.copyPairCode(identity.pairCode)
      .then(code => {
        setPairCopyNotice(`已复制串码 ${code}`);
        if (pairCopyTimer.current) clearTimeout(pairCopyTimer.current);
        pairCopyTimer.current = setTimeout(() => setPairCopyNotice(''), 2000);
      })
      .catch(() => setPairCopyNotice('复制失败，请重试'));
  };

  return (
    <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
      <View style={[styles.brandRow]}>
        <Text style={[styles.brand, { color: theme.text }]}>启椟 Durn</Text>
        <Text style={[styles.brandSub, { color: theme.subtext }]}>移动端 · Android 先行</Text>
      </View>

      <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
        <Text style={[styles.cardTitle, { color: theme.text }]}>本机身份</Text>
        {identity ? (
          <View style={styles.idList}>
            <IdRow theme={theme} label="设备名" value={identity.deviceName} />
            <IdRow theme={theme} label="型号" value={identity.hardwareModel} />
            <View style={styles.idRow}>
              <Text style={[styles.idLabel, { color: theme.subtext }]}>串码</Text>
              <View style={styles.pairCodeWrap}>
                <Text style={[styles.idValue, { color: theme.accent }]} selectable>
                  {identity.pairCode}
                </Text>
                <TouchableOpacity
                  onPress={copyPairCode}
                  accessibilityRole="button"
                  accessibilityLabel="复制配对串码"
                  style={[styles.copyBtn, { borderColor: theme.border }]}>
                  <Text style={[styles.copyBtnText, { color: theme.primary }]}>复制</Text>
                </TouchableOpacity>
              </View>
            </View>
            {pairCopyNotice ? (
              <Text
                accessibilityLiveRegion="polite"
                accessibilityRole="alert"
                style={[styles.copyFeedback, { color: theme.accent }]}>
                {pairCopyNotice}
              </Text>
            ) : null}
            <IdRow
              theme={theme}
              label="设备 ID"
              value={identity.deviceID.slice(0, 8) + '…'}
            />
            <IdRow
              theme={theme}
              label="公钥"
              value={identity.publicKey.slice(0, 16) + '…'}
            />
          </View>
        ) : (
          <Text style={[styles.muted, { color: theme.subtext }]}>正在从加密存储读取…</Text>
        )}
        <Text style={[styles.hint, { color: theme.subtext }]}>
          私钥仅存于 EncryptedSharedPreferences，不暴露给 JS。
        </Text>
      </View>

      <View style={styles.grid}>
        {PAGES.map(p => (
          <TouchableOpacity
            key={p.id}
            style={[styles.pageTile, { backgroundColor: theme.surface, borderColor: theme.border }]}
            onPress={() => onNavigate(p.id)}
            activeOpacity={0.7}>
            <Text style={[styles.pageTitle, { color: theme.text }]}>{p.title}</Text>
            <Text style={[styles.pageDesc, { color: theme.subtext }]}>{p.desc}</Text>
          </TouchableOpacity>
        ))}
      </View>
    </ScrollView>
  );
}

function IdRow({
  theme,
  label,
  value,
  accent,
}: {
  theme: DurnTheme;
  label: string;
  value: string;
  accent?: boolean;
}) {
  return (
    <View style={styles.idRow}>
      <Text style={[styles.idLabel, { color: theme.subtext }]}>{label}</Text>
      <Text
        style={[
          styles.idValue,
          { color: accent ? theme.accent : theme.text },
        ]}
        selectable>
        {value}
      </Text>
    </View>
  );
}

function PlaceholderScreen({
  theme,
  screen,
  onBack,
}: {
  theme: DurnTheme;
  screen: ScreenId;
  onBack: () => void;
}) {
  const page = PAGES.find(p => p.id === screen);
  return (
    <View style={styles.flex}>
      <Header theme={theme} title={page?.title ?? ''} onBack={onBack} />
      <View style={[styles.placeholder, { backgroundColor: theme.surface, borderColor: theme.border }]}>
        <Text style={[styles.placeholderTitle, { color: theme.text }]}>
          {page?.title}
        </Text>
        <Text style={[styles.placeholderDesc, { color: theme.subtext }]}>
          {page?.desc}
        </Text>
        <Text style={[styles.placeholderTag, { color: theme.warning }]}>功能开发中</Text>
      </View>
    </View>
  );
}

/** 模型管理：本地识别模型的下载、启用/停用与删除。 */
function ModelScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [status, setStatus] = useState<AsrStatus | null>(null);
  const [message, setMessage] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const refresh = useCallback(() => {
    DurnAsr.getStatus()
      .then(setStatus)
      .catch(err => setError(String(err?.message || err)));
  }, []);

  useEffect(() => {
    refresh();
    // 下载进度等状态变化时实时刷新。
    const sub = DeviceEventEmitter.addListener('onAsrState', refresh);
    return () => sub.remove();
  }, [refresh]);

  const download = async () => {
    setBusy(true);
    setError(null);
    try {
      setMessage(await DurnAsr.ensureModel());
    } catch (e) {
      setError((e as Error).message || '模型下载失败');
    } finally {
      setBusy(false);
      refresh();
    }
  };

  const toggleEnabled = async (enabled: boolean) => {
    setError(null);
    try {
      setMessage(await DurnAsr.setModelEnabled(enabled));
    } catch (e) {
      setError((e as Error).message || '操作失败');
    } finally {
      refresh();
    }
  };

  const removeModel = async () => {
    setError(null);
    try {
      setMessage(await DurnAsr.deleteModel());
    } catch (e) {
      setError((e as Error).message || '删除失败');
    } finally {
      refresh();
    }
  };

  const mb = (bytes: number) => (bytes / 1048576).toFixed(1);
  const downloading = busy && !!status && !status.modelReady;

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="模型管理" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {error ? <Text style={[styles.statusText, { color: theme.warning }]}>{error}</Text> : null}
        {message ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{message}</Text>
        ) : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.cardTitle, { color: theme.text }]}>中文语音识别模型</Text>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            sherpa-onnx 流式 Zipformer（14M · int8 量化）{'\n'}用于语音输入与 AI 录音笔转写，完全本地推理，不上传音频。
          </Text>
          <Text style={[styles.phraseMeta, { color: theme.subtext, marginTop: 8 }]}>
            {status?.modelId ?? '…'}
          </Text>
          <Text style={[styles.statLabel, { color: theme.text, marginTop: 10 }]}>
            {status?.modelDetail ?? '正在读取状态…'}
          </Text>
          <Text style={[styles.hint, { color: theme.subtext, marginTop: 4 }]}>
            已下载 {mb(status?.modelDownloadedBytes ?? 0)} MB / 共 {mb(status?.modelTotalBytes ?? 0)} MB
          </Text>

          {status && !status.modelReady && status.modelProgress > 0 ? (
            <View style={[styles.progressTrack, { backgroundColor: theme.border, marginTop: 8 }]}>
              <View
                style={[
                  styles.progressFill,
                  { backgroundColor: theme.primary, width: `${status.modelProgress}%` },
                ]}
              />
            </View>
          ) : null}

          {!status?.modelReady ? (
            <TouchableOpacity
              disabled={busy}
              onPress={download}
              style={[
                styles.primaryBtn,
                { backgroundColor: busy ? theme.border : theme.primary, marginTop: 12 },
              ]}>
              <Text style={[styles.primaryBtnText, { color: theme.onPrimary }]}>
                {downloading ? '正在下载…' : '下载模型（约 25 MB）'}
              </Text>
            </TouchableOpacity>
          ) : (
            <>
              <View style={[styles.switchRow, { marginTop: 12 }]}>
                <View style={styles.flex}>
                  <Text style={[styles.statLabel, { color: theme.text }]}>启用识别模型</Text>
                  <Text style={[styles.hint, { color: theme.subtext, marginTop: 4 }]}>
                    关闭后语音输入与录音转写不可用，模型文件保留。
                  </Text>
                </View>
                <Switch value={status.modelEnabled} onValueChange={toggleEnabled} />
              </View>
              <View style={[styles.diagnosticRow, { marginTop: 8 }]}>
                <TouchableOpacity onPress={removeModel}>
                  <Text style={[styles.diagnosticBtn, { color: theme.warning }]}>
                    删除模型文件（释放 {mb(status.modelDownloadedBytes)} MB）
                  </Text>
                </TouchableOpacity>
              </View>
            </>
          )}
        </View>

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.cardTitle, { color: theme.text }]}>存储位置</Text>
          <Text style={[styles.hint, { color: theme.subtext }]} selectable>
            {status?.modelDir ?? '…'}
          </Text>
          <Text style={[styles.hint, { color: theme.subtext, marginTop: 6 }]}>
            下载源：hf-mirror.com（失败自动回退 huggingface.co）；所有文件经 SHA-256 校验后启用。
          </Text>
        </View>
      </ScrollView>
    </View>
  );
}

function DevicesScreen({
  theme,
  onBack,
}: {  theme: DurnTheme;
  onBack: () => void;
}) {
  const [peers, setPeers] = useState<Peer[]>([]);
  const [paired, setPaired] = useState<PairedDevice[]>([]);
  const [started, setStarted] = useState(false);
  const [status, setStatus] = useState<string | null>(null);
  const [pairingPeer, setPairingPeer] = useState<Peer | null>(null);
  const [pairCode, setPairCode] = useState('');
  const [logs, setLogs] = useState<SyncLogEntry[]>([]);
  const [unpairTarget, setUnpairTarget] = useState<PairedDevice | null>(null);
  const [unpairBusy, setUnpairBusy] = useState(false);

  const refreshLogs = useCallback(() => {
    DurnSync.getSyncLog()
      .then(list => setLogs(list || []))
      .catch(() => {});
  }, []);

  useEffect(() => {
    const subs: EmitterSubscription[] = [];
    subs.push(
      DeviceEventEmitter.addListener('onPeersChanged', (list: Peer[]) => setPeers(list || [])),
    );
    subs.push(
      DeviceEventEmitter.addListener('onPairedChanged', (list: PairedDevice[]) =>
        setPaired(list || []),
      ),
    );
    subs.push(
      DeviceEventEmitter.addListener(
        'onPairResult',
        (r: { deviceID: string; name: string; success: boolean; message: string }) => {
          setStatus(r.message);
          if (r.success) setPairingPeer(null);
        },
      ),
    );
    subs.push(
      DeviceEventEmitter.addListener('onSyncLogChanged', () => refreshLogs()),
    );
    DurnSync.getPairedDevices().then(setPaired).catch(() => {});
    refreshLogs();
    setStarted(true);
    return () => {
      subs.forEach(s => s.remove());
    };
  }, [refreshLogs]);

  const isPaired = (deviceID: string) => paired.some(d => d.deviceID === deviceID);

  const doPair = async (peer: Peer) => {
    const code = pairCode.trim();
    if (!code) {
      setStatus('请输入桌面端显示的串码');
      return;
    }
    setStatus(`正在向 ${peer.displayName || peer.name} 发起配对…`);
    try {
      const msg = await DurnSync.pair(peer.key, code);
      setStatus(msg);
      setPairingPeer(null);
      setPairCode('');
    } catch (e) {
      setStatus((e as Error).message || '配对失败');
    }
  };

  const confirmUnpair = async () => {
    if (!unpairTarget || unpairBusy) return;
    const target = unpairTarget;
    setUnpairBusy(true);
    try {
      const msg = await DurnSync.unpair(target.deviceID);
      setStatus(msg);
      setUnpairTarget(null);
    } catch (e) {
      // 原生侧已回滚到原配对状态，这里只提示，不擅自移除列表项。
      setStatus((e as Error).message || '撤销配对失败，已保留原配对');
      setUnpairTarget(null);
    } finally {
      setUnpairBusy(false);
      refreshLogs();
    }
  };

  const diagPing = async (deviceID: string) => {
    const ok = await DurnSync.sendPing(deviceID);
    setStatus(ok ? '已发送正确签名 ping（桌面应记录“收到 ping”）' : '设备不在线，未发送');
  };
  const diagBadAuth = async (deviceID: string) => {
    const ok = await DurnSync.sendBadAuthProbe(deviceID);
    setStatus(ok ? '已发送错误签名探测帧（桌面应拒绝）' : '设备不在线，未发送');
  };

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="设备与配对" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {status ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{status}</Text>
        ) : null}

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>
          附近的启椟设备（Bonjour _durn-sync._tcp）
        </Text>
        {started && peers.length === 0 ? (
          <Text style={[styles.muted, { color: theme.subtext }]}>
            未发现设备。请确保桌面端启椟正在运行、已开启局域网同步，且与手机同一网络。
          </Text>
        ) : null}
        {peers.map(p => {
          const pairedHere = isPaired(p.deviceID);
          return (
            <View
              key={p.key}
              style={[styles.peerCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
              <Text style={[styles.peerName, { color: theme.text }]}>{p.displayName || p.name}</Text>
              <Text style={[styles.peerMeta, { color: theme.subtext }]}>{p.endpoint}</Text>
              {pairedHere ? (
                <>
                  <Text style={[styles.peerMeta, { color: theme.accent }]}>已配对</Text>
                  <View style={styles.diagnosticRow}>
                    <TouchableOpacity onPress={() => diagPing(p.deviceID)}>
                      <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>发 ping</Text>
                    </TouchableOpacity>
                    <TouchableOpacity onPress={() => diagBadAuth(p.deviceID)}>
                      <Text style={[styles.diagnosticBtn, { color: theme.warning }]}>错误签名探测</Text>
                    </TouchableOpacity>
                  </View>
                </>
              ) : (
                <TouchableOpacity onPress={() => { setPairingPeer(p); setPairCode(''); }}>
                  <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>配对…</Text>
                </TouchableOpacity>
              )}
            </View>
          );
        })}

        <Text style={[styles.sectionTitle, { color: theme.subtext, marginTop: 24 }]}>已配对设备</Text>
        {paired.length === 0 ? (
          <Text style={[styles.muted, { color: theme.subtext }]}>暂无已配对设备。</Text>
        ) : (
          paired.map(d => (
            <View
              key={d.deviceID}
              style={[styles.peerCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
              <Text style={[styles.peerName, { color: theme.text }]}>{d.name}</Text>
              <Text style={[styles.peerMeta, { color: theme.subtext }]}>
                {d.model || '未知型号'} · {d.deviceID.slice(0, 8)}
              </Text>
              <View style={styles.diagnosticRow}>
                <TouchableOpacity onPress={() => setUnpairTarget(d)}>
                  <Text style={[styles.diagnosticBtn, { color: theme.warning }]}>撤销配对</Text>
                </TouchableOpacity>
              </View>
            </View>
          ))
        )}

        <Text style={[styles.sectionTitle, { color: theme.subtext, marginTop: 24 }]}>
          连接、授权与同步日志
        </Text>
        <Text style={[styles.hint, { color: theme.subtext, marginTop: 0, marginBottom: 10 }]}>
          已配对设备互相信任，连接后静默同步；日志按天分组，仅保留最近 7 天，
          不记录输入内容、词条内容或串码明文。
        </Text>
        {logs.length === 0 ? (
          <Text style={[styles.muted, { color: theme.subtext }]}>暂无记录。</Text>
        ) : (
          groupSyncLogByDay(logs).map(group => (
            <View
              key={group.day}
              style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
              <Text style={[styles.logDayTitle, { color: theme.text }]}>{group.label}</Text>
              {group.entries.map(entry => (
                <View
                  key={entry.id}
                  style={[styles.logRow, { borderTopColor: theme.border }]}>
                  <Text style={[styles.logTime, { color: theme.subtext }]}>
                    {formatLogTime(entry.timeMs)}
                  </Text>
                  <View style={styles.flex}>
                    <Text style={[styles.logMeta, { color: theme.text }]}>
                      <Text style={{ color: theme.primary }}>{eventKindLabel(entry.kind)}</Text>
                      {' · '}
                      {entry.deviceName}
                      {' · '}
                      <Text
                        style={{
                          color: entry.result === 'success' ? theme.accent : theme.warning,
                        }}>
                        {resultLabel(entry.result)}
                      </Text>
                    </Text>
                    {entry.reason ? (
                      <Text style={[styles.logReason, { color: theme.subtext }]}>
                        {entry.reason}
                      </Text>
                    ) : null}
                    {entry.kind === 'sync' && (entry.recordCount ?? 0) > 0 ? (
                      <Text style={[styles.logReason, { color: theme.subtext }]}>
                        {entry.incremental ? '增量' : '全量'} · {entry.recordCount ?? 0} 条 ·{' '}
                        耗时 {entry.durationMs ?? 0}ms
                      </Text>
                    ) : null}
                  </View>
                </View>
              ))}
            </View>
          ))
        )}
      </ScrollView>

      {pairingPeer ? (
        <View style={styles.dialogOverlay}>
          <View style={[styles.dialogCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.dialogTitle, { color: theme.text }]}>
              与 {pairingPeer.displayName || pairingPeer.name} 配对
            </Text>
            <Text style={[styles.muted, { color: theme.subtext, marginBottom: 12 }]}>
              请在桌面端启椟的同步设置中查看本机串码（形如 DURN-XXXX-XXXX），输入后桌面端会弹出确认。
            </Text>
            <TextInput
              value={pairCode}
              onChangeText={setPairCode}
              placeholder="DURN-XXXX-XXXX"
              placeholderTextColor={theme.subtext}
              autoCapitalize="characters"
              autoCorrect={false}
              style={[styles.codeInput, { color: theme.text, borderColor: theme.border }]}
            />
            <View style={styles.dialogBtnRow}>
              <TouchableOpacity onPress={() => setPairingPeer(null)}>
                <Text style={[styles.dialogBtn, { color: theme.subtext }]}>取消</Text>
              </TouchableOpacity>
              <TouchableOpacity onPress={() => doPair(pairingPeer)}>
                <Text style={[styles.dialogBtn, { color: theme.primary }]}>确认配对</Text>
              </TouchableOpacity>
            </View>
          </View>
        </View>
      ) : null}

      {unpairTarget ? (
        <View style={styles.dialogOverlay}>
          <View style={[styles.dialogCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.dialogTitle, { color: theme.text }]}>
              撤销与 {unpairTarget.name} 的配对
            </Text>
            <Text style={[styles.muted, { color: theme.subtext, marginBottom: 16 }]}>
              撤销后将停止对该设备的自动同步，并清除本机保存的配对凭证；重新连接需要再次配对。
              设备上的词库与设置不受影响。
            </Text>
            <View style={styles.dialogBtnRow}>
              <TouchableOpacity disabled={unpairBusy} onPress={() => setUnpairTarget(null)}>
                <Text style={[styles.dialogBtn, { color: theme.subtext }]}>取消</Text>
              </TouchableOpacity>
              <TouchableOpacity disabled={unpairBusy} onPress={confirmUnpair}>
                <Text style={[styles.dialogBtn, { color: theme.warning }]}>
                  {unpairBusy ? '正在撤销…' : '确认撤销'}
                </Text>
              </TouchableOpacity>
            </View>
          </View>
        </View>
      ) : null}
    </View>
  );
}

function VoiceScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [status, setStatus] = useState<AsrStatus | null>(null);
  const [partial, setPartial] = useState('');
  const [transcript, setTranscript] = useState('');
  const [asrStatus, setAsrStatus] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [recording, setRecording] = useState(false);
  const [progress, setProgress] = useState(0);
  const [stateText, setStateText] = useState('');
  const [elapsedMs, setElapsedMs] = useState(0);

  const refresh = useCallback(() => {
    DurnAsr.getStatus().then(setStatus).catch(() => {});
  }, []);

  useEffect(() => {
    const subs: EmitterSubscription[] = [
      DeviceEventEmitter.addListener(
        'onAsrState',
        (e: { state: string; message: string; progress: number }) => {
          setStateText(e.message);
          setProgress(e.progress);
          if (e.state === 'error') setError(e.message);
          if (e.state === 'recording') setRecording(true);
        },
      ),
      DeviceEventEmitter.addListener('onAsrPartial', (e: { text: string }) =>
        setPartial(e.text),
      ),
    ];
    refresh();
    return () => subs.forEach(s => s.remove());
  }, [refresh]);

  const ensureModel = async () => {
    setError(null);
    setBusy(true);
    setStateText('正在下载模型…');
    try {
      const message = await DurnAsr.ensureModel();
      setStateText(message);
      setProgress(100);
    } catch (e) {
      setError((e as Error).message || '模型下载失败');
      setStateText('');
    } finally {
      setBusy(false);
      refresh();
    }
  };

  const toggleRecord = async () => {
    setError(null);
    if (recording) {
      setBusy(true);
      setStateText('正在本地识别…');
      try {
        const result = await DurnAsr.stopRecording();
        setTranscript(result.transcript);
        setAsrStatus(result.asrStatus);
        setElapsedMs(Math.round(result.elapsedMs));
        setStateText(
          result.transcript
            ? `识别完成 · 推理 ${Math.round(result.elapsedMs)}ms`
            : '未识别到语音',
        );
      } catch (e) {
        setError((e as Error).message || '识别失败');
      } finally {
        setRecording(false);
        setBusy(false);
        refresh();
      }
      return;
    }

    let granted = status?.permissionGranted ?? false;
    if (!granted) {
      try {
        const result = await PermissionsAndroid.request(
          PermissionsAndroid.PERMISSIONS.RECORD_AUDIO,
        );
        granted = result === PermissionsAndroid.RESULTS.GRANTED;
      } catch (_) {
        granted = false;
      }
    }
    if (!granted) {
      setError('未授予麦克风权限，无法录音。请在系统设置中允许「启椟 Durn」使用麦克风。');
      refresh();
      return;
    }

    setBusy(true);
    setPartial('');
    setTranscript('');
    setAsrStatus('');
    setProgress(0);
    setStateText('正在准备…');
    try {
      await DurnAsr.startRecording(`voice_${Date.now()}`);
      setRecording(true);
      setStateText('正在听… 再次点击结束');
    } catch (e) {
      setError((e as Error).message || '无法开始录音');
    } finally {
      setBusy(false);
      refresh();
    }
  };

  const modelReady = status?.modelReady ?? false;
  const permission = status?.permissionGranted ?? false;

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="语音输入" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {error ? <Text style={[styles.statusText, { color: theme.warning }]}>{error}</Text> : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>识别模型</Text>
            <Text style={[styles.statValue, { color: modelReady ? theme.accent : theme.warning }]}>
              {modelReady ? '已就绪 · 本地推理' : busy ? '准备中' : '未下载'}
            </Text>
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            {status?.modelDetail ?? 'sherpa-onnx 中文量化模型（约 25MB）'}
          </Text>
          {!modelReady || progress > 0 ? (
            <View style={[styles.progressTrack, { backgroundColor: theme.border }]}>
              <View
                style={[
                  styles.progressFill,
                  { backgroundColor: theme.primary, width: `${Math.max(progress, busy ? 2 : 0)}%` },
                ]}
              />
            </View>
          ) : null}
          {!modelReady ? (
            <TouchableOpacity
              disabled={busy}
              onPress={ensureModel}
              style={[styles.secondaryBtn, { borderColor: theme.border, marginTop: 10 }]}>
              <Text style={[styles.secondaryBtnText, { color: theme.primary }]}>
                {busy ? '下载中…' : '下载模型'}
              </Text>
            </TouchableOpacity>
          ) : null}

          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>麦克风权限</Text>
            <Text style={[styles.statValue, { color: permission ? theme.accent : theme.warning }]}>
              {permission ? '已授权' : '未授权'}
            </Text>
          </View>

          <TouchableOpacity
            disabled={busy}
            onPress={toggleRecord}
            style={[
              styles.primaryBtn,
              {
                backgroundColor: busy ? theme.border : recording ? theme.warning : theme.primary,
                marginTop: 8,
              },
            ]}>
            <Text style={[styles.primaryBtnText, { color: theme.onPrimary }]}>
              {busy ? '处理中…' : recording ? '结束并识别' : '开始语音输入'}
            </Text>
          </TouchableOpacity>
          {stateText ? (
            <Text style={[styles.hint, { color: theme.subtext, marginTop: 8 }]}>{stateText}</Text>
          ) : null}
          {partial && recording ? (
            <Text style={[styles.statValue, { color: theme.text, marginTop: 6 }]}>
              实时：{partial}
            </Text>
          ) : null}
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>转写结果</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          {transcript ? (
            <>
              <Text style={[styles.transcriptText, { color: theme.text }]}>{transcript}</Text>
              <Text style={[styles.hint, { color: theme.subtext }]}>
                asrStatus={asrStatus} · 推理 {elapsedMs}ms · 完全本地离线
              </Text>
            </>
          ) : (
            <Text style={[styles.muted, { color: theme.subtext }]}>
              尚无转写结果。点击「开始语音输入」说一句中文。
            </Text>
          )}
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>实体键盘联动</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.hint, { color: theme.text, lineHeight: 22 }]}>
            启椟输入法底部有「语音」键：在任意输入框点「语音」，说完再点「结束」，转写文本会直接上屏到当前输入框。
          </Text>
        </View>
      </ScrollView>
    </View>
  );
}

function RecorderScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [notes, setNotes] = useState<RecorderNote[]>([]);
  const [recording, setRecording] = useState(false);
  const [busy, setBusy] = useState(false);
  const [syncing, setSyncing] = useState(false);
  const [stateText, setStateText] = useState('');
  const [message, setMessage] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [playingId, setPlayingId] = useState<string | null>(null);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editText, setEditText] = useState('');
  const currentNoteId = useRef<string | null>(null);

  const refresh = useCallback(() => {
    DurnSync.listRecorderNotes()
      .then(setNotes)
      .catch(err => setError(String(err?.message || err)));
  }, []);

  useEffect(() => {
    refresh();
    const subs: EmitterSubscription[] = [
      DeviceEventEmitter.addListener('onRecorderChanged', refresh),
      DeviceEventEmitter.addListener(
        'onAsrState',
        (e: { state: string; message: string; progress: number }) => {
          if (e.state === 'downloading') {
            setStateText(`下载语音模型 ${e.progress}%`);
          } else if (e.state === 'preparing') {
            setStateText('正在加载本地模型…');
          } else if (e.state === 'recording') {
            setStateText('正在听… 再次点击结束并转写');
          } else if (e.state === 'error') {
            setError(e.message);
          }
        },
      ),
    ];
    return () => subs.forEach(s => s.remove());
  }, [refresh]);

  const toggleRecord = async () => {
    setError(null);
    setMessage('');
    if (recording) {
      setBusy(true);
      setStateText('正在本地识别…');
      try {
        const result = await DurnAsr.stopRecording();
        const id = currentNoteId.current || `note_${Date.now()}`;
        const fileName = result.audioPath.split('/').pop() || '';
        const status = result.transcript
          ? result.asrStatus === 'onDevice'
            ? 'onDevice'
            : 'partial'
          : 'unavailable';
        await DurnSync.saveRecorderNote(
          id,
          `录音 ${formatClock(result.durationMs / 1000)}`,
          result.durationMs / 1000,
          fileName,
          result.transcript,
          status,
        );
        setStateText(
          result.transcript
            ? `已保存 · 识别 ${Math.round(result.elapsedMs)}ms`
            : '未识别到语音，已保存音频',
        );
        refresh();
      } catch (e) {
        setError((e as Error).message || '录音保存失败');
      } finally {
        setRecording(false);
        setBusy(false);
      }
      return;
    }
    let granted = (await DurnAsr.getStatus()).permissionGranted;
    if (!granted) {
      const r = await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.RECORD_AUDIO);
      granted = r === PermissionsAndroid.RESULTS.GRANTED;
    }
    if (!granted) {
      setError('未授予麦克风权限，无法录音。');
      return;
    }
    setBusy(true);
    setStateText('正在准备…');
    try {
      const id = `note_${Date.now()}`;
      await DurnAsr.startRecording(id);
      currentNoteId.current = id;
      setRecording(true);
      setStateText('正在听… 再次点击结束并转写');
    } catch (e) {
      setError((e as Error).message || '无法开始录音');
    } finally {
      setBusy(false);
    }
  };

  const syncNow = async () => {
    setSyncing(true);
    setError(null);
    setMessage('');
    try {
      const msg = await DurnSync.syncNow();
      setMessage(msg);
      refresh();
    } catch (e) {
      setError((e as Error).message || '同步失败');
    } finally {
      setSyncing(false);
    }
  };

  const play = async (note: RecorderNote) => {
    setError(null);
    try {
      if (playingId === note.id) {
        DurnSync.stopRecorderAudio();
        setPlayingId(null);
        return;
      }
      const ok = await DurnSync.playRecorderAudio(note.id);
      setPlayingId(ok ? note.id : null);
      if (!ok) setError('本机没有该笔记的音频文件（跨端同步仅含文本）');
    } catch (e) {
      setError((e as Error).message || '播放失败');
    }
  };

  const saveEdit = async (id: string) => {
    try {
      await DurnSync.updateRecorderTranscript(id, editText);
      setEditingId(null);
      setEditText('');
      refresh();
    } catch (e) {
      setError((e as Error).message || '保存失败');
    }
  };

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="AI 录音笔" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {error ? <Text style={[styles.statusText, { color: theme.warning }]}>{error}</Text> : null}
        {message ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{message}</Text>
        ) : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>本地笔记</Text>
            <Text style={[styles.statValue, { color: theme.text }]}>{notes.length} 条</Text>
          </View>
          <TouchableOpacity
            disabled={busy}
            onPress={toggleRecord}
            style={[
              styles.primaryBtn,
              {
                backgroundColor: busy ? theme.border : recording ? theme.warning : theme.primary,
                marginTop: 10,
              },
            ]}>
            <Text style={[styles.primaryBtnText, { color: theme.onPrimary }]}>
              {busy ? '处理中…' : recording ? '结束并转写' : '开始录音'}
            </Text>
          </TouchableOpacity>
          <TouchableOpacity
            disabled={syncing}
            onPress={syncNow}
            style={[styles.secondaryBtn, { borderColor: theme.border, marginTop: 10 }]}>
            <Text style={[styles.secondaryBtnText, { color: theme.primary }]}>
              {syncing ? '同步中…' : '立即同步到桌面'}
            </Text>
          </TouchableOpacity>
          {stateText ? (
            <Text style={[styles.hint, { color: theme.subtext }]}>{stateText}</Text>
          ) : null}
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>录音笔记</Text>
        {notes.length === 0 ? (
          <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.muted, { color: theme.subtext }]}>
              尚无笔记。点击「开始录音」，结束后自动本地转写并保存。
            </Text>
          </View>
        ) : (
          notes.map(note => (
            <View
              key={note.id}
              style={[styles.phraseCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
              <Text style={[styles.phraseTitle, { color: theme.text }]}>{note.title}</Text>
              <Text style={[styles.phraseMeta, { color: theme.subtext }]}>
                {formatTime(note.createdAt)} · {formatClock(note.duration)} ·{' '}
                {asrStatusLabel(note.asrStatus)}
                {note.sourceDeviceID ? ` · 来自 ${note.sourceDeviceID.slice(0, 8)}` : ''}
              </Text>
              {editingId === note.id ? (
                <>
                  <TextInput
                    value={editText}
                    onChangeText={setEditText}
                    placeholder="编辑转录文本"
                    placeholderTextColor={theme.subtext}
                    multiline
                    style={[
                      styles.codeInput,
                      styles.textarea,
                      { color: theme.text, borderColor: theme.border },
                    ]}
                  />
                  <View style={styles.diagnosticRow}>
                    <TouchableOpacity onPress={() => saveEdit(note.id)}>
                      <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>保存</Text>
                    </TouchableOpacity>
                    <TouchableOpacity onPress={() => setEditingId(null)}>
                      <Text style={[styles.diagnosticBtn, { color: theme.subtext }]}>取消</Text>
                    </TouchableOpacity>
                  </View>
                </>
              ) : (
                <Text style={[styles.phrasePreview, { color: note.transcript ? theme.text : theme.subtext }]}>
                  {note.transcript || '（无转写文本）'}
                </Text>
              )}
              {editingId !== note.id ? (
                <View style={styles.diagnosticRow}>
                  <TouchableOpacity onPress={() => play(note)}>
                    <Text
                      style={[
                        styles.diagnosticBtn,
                        { color: note.hasAudio ? theme.primary : theme.subtext },
                      ]}>
                      {playingId === note.id ? '停止' : '播放'}
                    </Text>
                  </TouchableOpacity>
                  <TouchableOpacity
                    onPress={() => {
                      setEditingId(note.id);
                      setEditText(note.transcript);
                    }}>
                    <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>编辑转录</Text>
                  </TouchableOpacity>
                </View>
              ) : null}
            </View>
          ))
        )}
      </ScrollView>
    </View>
  );
}

function asrStatusLabel(status: string): string {
  switch (status) {
    case 'onDevice':
      return '本机转写';
    case 'partial':
      return '转写中断';
    case 'manual':
      return '手动记录';
    default:
      return '仅音频';
  }
}

function formatClock(seconds: number): string {
  const total = Math.max(0, Math.round(seconds));
  return `${String(Math.floor(total / 60)).padStart(2, '0')}:${String(total % 60).padStart(2, '0')}`;
}

function formatTime(seconds: number): string {
  const d = new Date(seconds * 1000);
  return `${d.getMonth() + 1}-${d.getDate()} ${String(d.getHours()).padStart(2, '0')}:${String(
    d.getMinutes(),
  ).padStart(2, '0')}`;
}

function ClipboardScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [state, setState] = useState<ClipboardState | null>(null);
  const [targets, setTargets] = useState<AirTarget[]>([]);
  const [message, setMessage] = useState('');
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(() => {
    DurnSync.getClipboardState()
      .then(setState)
      .catch(err => setError(String(err?.message || err)));
    DurnSync.listAirTargets().then(setTargets).catch(() => {});
  }, []);

  useEffect(() => {
    refresh();
    const subs: EmitterSubscription[] = [
      DeviceEventEmitter.addListener('onClipboardChanged', refresh),
      DeviceEventEmitter.addListener('onPeersChanged', refresh),
      DeviceEventEmitter.addListener('onPairedChanged', refresh),
    ];
    return () => subs.forEach(s => s.remove());
  }, [refresh]);

  const sendToDevice = async (text: string, deviceID: string) => {
    setError(null);
    try {
      setMessage(await DurnSync.sendClipboard(text, deviceID));
    } catch (e) {
      setError((e as Error).message || '发送失败');
    }
  };

  const removeEntry = async (id: string) => {
    setError(null);
    try {
      await DurnSync.deleteClipboardEntry(id);
      refresh();
    } catch (e) {
      setError((e as Error).message || '删除失败');
    }
  };

  const confirm = async (accept: boolean) => {
    setError(null);
    try {
      setMessage(await DurnSync.confirmPendingTransfer(accept));
      refresh();
    } catch (e) {
      setError((e as Error).message || '操作失败');
    }
  };

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="剪贴板历史" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {error ? <Text style={[styles.statusText, { color: theme.warning }]}>{error}</Text> : null}
        {message ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{message}</Text>
        ) : null}

        {state?.pendingText ? (
          <View
            style={[
              styles.pendingCard,
              { backgroundColor: theme.surface, borderColor: theme.warning, marginBottom: 12 },
            ]}>
            <Text style={[styles.cardTitle, { color: theme.text }]}>
              来自 {state.pendingPeer} 的剪贴板
            </Text>
            <Text style={[styles.phrasePreview, { color: theme.text }]} numberOfLines={3}>
              {state.pendingText}
            </Text>
            <View style={styles.diagnosticRow}>
              <TouchableOpacity onPress={() => confirm(true)}>
                <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>接收</Text>
              </TouchableOpacity>
              <TouchableOpacity onPress={() => confirm(false)}>
                <Text style={[styles.diagnosticBtn, { color: theme.subtext }]}>忽略</Text>
              </TouchableOpacity>
            </View>
          </View>
        ) : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.switchRow}>
            <View style={styles.flex}>
              <Text style={[styles.statLabel, { color: theme.text }]}>自动同步剪贴板</Text>
              <Text style={[styles.hint, { color: theme.subtext, marginTop: 4 }]}>
                默认开启。本机复制会自动发到在线已配对设备；桌面也开启时接收免确认。
              </Text>
            </View>
            <Switch
              value={state?.autoSync ?? false}
              onValueChange={v => {
                DurnSync.setClipboardAutoSync(v);
                refresh();
              }}
            />
          </View>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>
          最近复制（最多 99 条）
        </Text>
        {(state?.entries.length ?? 0) === 0 ? (
          <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.muted, { color: theme.subtext }]}>
              暂无记录。复制任意文本后会自动出现在这里。
            </Text>
          </View>
        ) : (
          state!.entries.slice(0, 99).map(e => (
            <View
              key={e.id}
              style={[styles.phraseCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
              <Text
                style={[styles.phrasePreview, { color: theme.text }]}
                numberOfLines={3}>
                {e.text}
              </Text>
              <Text style={[styles.phraseMeta, { color: theme.subtext }]}>
                {e.source} · {formatTime(e.updatedAt)}
              </Text>
              <View style={styles.diagnosticRow}>
                <TouchableOpacity onPress={() => removeEntry(e.id)}>
                  <Text style={[styles.diagnosticBtn, { color: theme.warning }]}>删除</Text>
                </TouchableOpacity>
                {targets.map(t => (
                  <TouchableOpacity
                    key={t.deviceID}
                    onPress={() => sendToDevice(e.text, t.deviceID)}>
                    <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>
                      发送到 {t.name}
                    </Text>
                  </TouchableOpacity>
                ))}
              </View>
              {targets.length === 0 ? (
                <Text style={[styles.hint, { color: theme.subtext }]}>
                  没有在线的已配对设备，暂时无法发送。
                </Text>
              ) : null}
            </View>
          ))
        )}
      </ScrollView>
    </View>
  );
}

function AirTransferScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [targets, setTargets] = useState<AirTarget[]>([]);
  const [selectedIds, setSelectedIds] = useState<string[]>([]);
  const [text, setText] = useState('');
  const [pickedFiles, setPickedFiles] = useState<AirPickedFile[]>([]);
  const [progress, setProgress] = useState({ sent: 0, total: 0, name: '' });
  const [fileIndex, setFileIndex] = useState({ index: 0, total: 0 });
  const [air, setAir] = useState<AirState | null>(null);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(() => {
    DurnSync.listAirTargets().then(list => {
      setTargets(list);
      // 保留仍在线的选中设备；一个都没选中时默认选第一台，支持同时发往多台。
      setSelectedIds(prev => {
        const kept = prev.filter(id => list.some(t => t.deviceID === id));
        return kept.length > 0 ? kept : list.slice(0, 1).map(t => t.deviceID);
      });
    }).catch(() => {});
    DurnSync.getAirState().then(setAir).catch(() => {});
  }, []);

  useEffect(() => {
    refresh();
    const subs: EmitterSubscription[] = [
      DeviceEventEmitter.addListener('onPeersChanged', refresh),
      DeviceEventEmitter.addListener('onPairedChanged', refresh),
      DeviceEventEmitter.addListener('onAirChanged', refresh),
      DeviceEventEmitter.addListener(
        'onAirProgress',
        (e: { sent: number; total: number; name: string; finished: boolean }) => {
          setProgress({ sent: e.sent, total: e.total, name: e.name });
        },
      ),
      DeviceEventEmitter.addListener(
        'onSyncResult',
        (e: { success: boolean; message: string }) => {
          if (e.success) setMessage(e.message);
          else setError(e.message);
        },
      ),
    ];
    return () => subs.forEach(s => s.remove());
  }, [refresh]);

  const sendText = async () => {
    if (!text.trim()) {
      setError('请输入要传送的文本');
      return;
    }
    if (selectedTargets.length === 0) {
      setError('请先选择接收设备');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      // 逐台发送，单台失败不影响其它设备。
      let ok = 0;
      const failures: string[] = [];
      for (const t of selectedTargets) {
        try {
          await DurnSync.sendAirText(text.trim(), t.deviceID);
          ok += 1;
        } catch (e) {
          failures.push(`${t.name}：${(e as Error).message || '发送失败'}`);
        }
      }
      setMessage(`已向 ${ok}/${selectedTargets.length} 台设备发送文本`);
      if (failures.length > 0) setError(failures.join('；'));
      if (ok > 0) setText('');
    } finally {
      setBusy(false);
    }
  };

  const chooseFile = async () => {
    setError(null);
    try {
      const files = await DurnSync.pickFile();
      if (!files || files.length === 0) return;
      if (files.length > MAX_AIR_FILES) {
        setError(`最多同时选择 ${MAX_AIR_FILES} 个文件，已取前 ${MAX_AIR_FILES} 个`);
      }
      setPickedFiles(files.slice(0, MAX_AIR_FILES));
    } catch (e) {
      setError((e as Error).message || '选择文件失败');
    }
  };

  const sendFiles = async () => {
    if (pickedFiles.length === 0) {
      setError('请先选择文件');
      return;
    }
    if (selectedTargets.length === 0) {
      setError('请先选择接收设备');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      // 文件 × 设备逐个发送：进度条对应当前文件，单条失败不中断其余发送。
      let ok = 0;
      let total = 0;
      const failures: string[] = [];
      setFileIndex({ index: 0, total: pickedFiles.length });
      for (let i = 0; i < pickedFiles.length; i++) {
        const file = pickedFiles[i];
        setFileIndex({ index: i + 1, total: pickedFiles.length });
        setProgress({ sent: 0, total: 0, name: file.name });
        for (const t of selectedTargets) {
          total += 1;
          try {
            await DurnSync.sendAirFile(file.path, t.deviceID);
            ok += 1;
          } catch (e) {
            failures.push(`${file.name} → ${t.name}：${(e as Error).message || '发送失败'}`);
          }
        }
      }
      setMessage(`文件发送完成：成功 ${ok}/${total} 次`);
      if (failures.length > 0) setError(failures.join('；'));
      setPickedFiles([]);
      setFileIndex({ index: 0, total: 0 });
      refresh();
    } finally {
      setBusy(false);
    }
  };

  const pairWithCode = async () => {
    const target = targets.find(t => t.deviceID === selectedIds[0]);
    if (!target) {
      setError('请先选择在线设备');
      return;
    }
    if (!/^\d{6}$/.test(code.trim())) {
      setError('连接码必须是 6 位数字');
      return;
    }
    setError(null);
    try {
      setMessage(await DurnSync.pair(target.peerKey, code.trim()));
      setCode('');
    } catch (e) {
      setError((e as Error).message || '配对失败');
    }
  };

  const confirmFile = async (accept: boolean) => {
    setError(null);
    try {
      setMessage(await DurnSync.confirmPendingFile(accept));
      refresh();
    } catch (e) {
      setError((e as Error).message || '操作失败');
    }
  };

  const selectedTargets = targets.filter(t => selectedIds.includes(t.deviceID));
  const targetSummary = selectedTargets.length === 0
    ? '目标设备'
    : selectedTargets.length === 1
      ? selectedTargets[0].name
      : `${selectedTargets.length} 台设备`;

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="隔空传送" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {error ? <Text style={[styles.statusText, { color: theme.warning }]}>{error}</Text> : null}
        {message ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{message}</Text>
        ) : null}

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>接收设备</Text>
        {targets.length === 0 ? (
          <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.muted, { color: theme.subtext }]}>
              没有在线的已配对设备。请先在「设备与配对」连接桌面端。
            </Text>
          </View>
        ) : (
          targets.map(t => {
            const checked = selectedIds.includes(t.deviceID);
            return (
              <TouchableOpacity
                key={t.deviceID}
                onPress={() =>
                  setSelectedIds(prev =>
                    prev.includes(t.deviceID)
                      ? prev.filter(id => id !== t.deviceID)
                      : [...prev, t.deviceID],
                  )
                }
                style={[
                  styles.card,
                  {
                    backgroundColor: theme.surface,
                    borderColor: checked ? theme.primary : theme.border,
                    marginBottom: 8,
                  },
                ]}>
                <Text style={[styles.cardTitle, { color: theme.text }]}>
                  {t.name}
                  {checked ? ' · 已选择' : ''}
                </Text>
                <Text style={[styles.hint, { color: theme.subtext }]}>
                  {t.model || '未知型号'} · {t.channel.toUpperCase()}
                </Text>
              </TouchableOpacity>
            );
          })
        )}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.cardTitle, { color: theme.text }]}>发送文本</Text>
          <View style={styles.textareaWrap}>
            <TextInput
              value={text}
              onChangeText={setText}
              placeholder="输入要传送到桌面的文本"
              placeholderTextColor={theme.subtext}
              multiline
              style={[
                styles.codeInput,
                styles.textarea,
                styles.textareaWithSend,
                { color: theme.text, borderColor: theme.border, marginBottom: 0 },
              ]}
            />
            <TouchableOpacity
              disabled={busy || selectedTargets.length === 0}
              onPress={sendText}
              style={[
                styles.textareaSendBtn,
                { borderColor: selectedTargets.length > 0 ? theme.primary : theme.border },
              ]}>
              <Text
                style={[
                  styles.textareaSendText,
                  { color: selectedTargets.length > 0 ? theme.primary : theme.subtext },
                ]}>
                发送到 {targetSummary}
              </Text>
            </TouchableOpacity>
          </View>
        </View>

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.cardTitle, { color: theme.text }]}>发送文件</Text>
          {/* 与发送文本同款大框：左上选择文件，右下角小号描边发送按钮。 */}
          <View style={[styles.codeInput, styles.filePickBox, { borderColor: theme.border }]}>
            <TouchableOpacity onPress={chooseFile}>
              <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>
                {pickedFiles.length > 0 ? '重新选择' : '选择文件'}
              </Text>
            </TouchableOpacity>
            {pickedFiles.length === 0 ? (
              <Text style={[styles.hint, { color: theme.subtext, marginTop: 6 }]}>
                最多 {MAX_AIR_FILES} 个文件 · 512KB 分块传输；接收端保存到「下载/Durn」。
              </Text>
            ) : (
              pickedFiles.map(f => (
                <Text
                  key={f.path}
                  numberOfLines={1}
                  style={[styles.filePickItem, { color: theme.text }]}>
                  {f.name} · {(f.size / 1024).toFixed(1)} KB
                </Text>
              ))
            )}
            {progress.total > 0 ? (
              <>
                <View style={[styles.progressTrack, { backgroundColor: theme.border, marginTop: 8 }]}>
                  <View
                    style={[
                      styles.progressFill,
                      {
                        backgroundColor: theme.primary,
                        width: `${Math.round((progress.sent / Math.max(1, progress.total)) * 100)}%`,
                      },
                    ]}
                  />
                </View>
                <Text style={[styles.hint, { color: theme.subtext }]}>
                  {fileIndex.total > 1 ? `(${fileIndex.index}/${fileIndex.total}) ` : ''}
                  {progress.name} · {progress.sent}/{progress.total} 块
                </Text>
              </>
            ) : null}
            <TouchableOpacity
              disabled={busy || pickedFiles.length === 0 || selectedTargets.length === 0}
              onPress={sendFiles}
              style={[
                styles.textareaSendBtn,
                {
                  borderColor:
                    pickedFiles.length > 0 && selectedTargets.length > 0 ? theme.primary : theme.border,
                },
              ]}>
              <Text
                style={[
                  styles.textareaSendText,
                  {
                    color:
                      pickedFiles.length > 0 && selectedTargets.length > 0 ? theme.primary : theme.subtext,
                  },
                ]}>
                发送文件
              </Text>
            </TouchableOpacity>
          </View>
        </View>

        {air?.pendingFileName ? (
          <View
            style={[
              styles.pendingCard,
              { backgroundColor: theme.surface, borderColor: theme.warning, marginBottom: 12 },
            ]}>
            <Text style={[styles.cardTitle, { color: theme.text }]}>
              来自 {air.pendingFrom} 的文件
            </Text>
            <Text style={[styles.phrasePreview, { color: theme.text }]}>
              {air.pendingFileName} · {(air.pendingFileSize / 1024).toFixed(1)} KB
            </Text>
            <View style={styles.diagnosticRow}>
              <TouchableOpacity onPress={() => confirmFile(true)}>
                <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>接收并保存</Text>
              </TouchableOpacity>
              <TouchableOpacity onPress={() => confirmFile(false)}>
                <Text style={[styles.diagnosticBtn, { color: theme.subtext }]}>拒绝</Text>
              </TouchableOpacity>
            </View>
          </View>
        ) : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.cardTitle, { color: theme.text }]}>6 位临时连接码</Text>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            输入桌面端「隔空传送」页显示的 6 位数字，5 分钟内有效，成功后立即作废。
          </Text>
          <TextInput
            value={code}
            onChangeText={setCode}
            placeholder="123456"
            placeholderTextColor={theme.subtext}
            keyboardType="number-pad"
            maxLength={6}
            style={[styles.codeInput, { color: theme.text, borderColor: theme.border }]}
          />
          <TouchableOpacity onPress={pairWithCode}>
            <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>使用连接码配对</Text>
          </TouchableOpacity>
        </View>
      </ScrollView>
    </View>
  );
}

function KeyboardScreen({
  theme,
  appearanceMode,
  onChangeAppearance,
  onBack,
  onNavigate,
}: {
  theme: DurnTheme;
  appearanceMode: AppearanceMode;
  onChangeAppearance: (mode: AppearanceMode) => void;
  onBack: () => void;
  onNavigate: (s: ScreenId) => void;
}) {
  const [status, setStatus] = useState<ImeStatus | null>(null);
  const [prefs, setPrefs] = useState<KeyFeedbackPrefs>({ keySound: true, keyHaptic: true });
  const [inputPrefs, setInputPrefs] = useState<InputPrefs>({ chinesePunctuation: false });
  const [appInfo, setAppInfo] = useState<AppInfo | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const refresh = useCallback(() => {
    DurnIme.getStatus().then(setStatus).catch(() => {});
    DurnIme.getKeyFeedback().then(setPrefs).catch(() => {});
    DurnIme.getInputPrefs().then(setInputPrefs).catch(() => {});
    DurnIme.getAppInfo().then(setAppInfo).catch(() => {});
  }, []);

  useEffect(() => {
    refresh();
    // 从系统输入法设置 / 其它页面返回时重新读取，避免状态停留在进入时的快照。
    const sub = AppState.addEventListener('change', state => {
      if (state === 'active') refresh();
    });
    return () => sub.remove();
  }, [refresh]);

  const updateSound = (enabled: boolean) => {
    setPrefs(p => ({ ...p, keySound: enabled }));
    DurnIme.setKeySound(enabled);
  };

  const updateHaptic = (enabled: boolean) => {
    setPrefs(p => ({ ...p, keyHaptic: enabled }));
    DurnIme.setKeyHaptic(enabled);
  };

  const updateChinesePunctuation = (enabled: boolean) => {
    setInputPrefs(p => ({ ...p, chinesePunctuation: enabled }));
    DurnIme.setChinesePunctuation(enabled);
  };

  const openCommunity = () => {
    setNotice(null);
    Linking.openURL(COMMUNITY_URL).catch(() => {
      setNotice(`暂时无法打开社区链接：${COMMUNITY_URL}`);
    });
  };

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="键盘设置" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>输入法启用</Text>
            <Text
              style={[
                styles.statValue,
                { color: status?.enabled ? theme.accent : theme.warning },
              ]}>
              {status?.enabled ? '已启用' : '未启用'}
            </Text>
          </View>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>当前输入法</Text>
            <Text
              style={[
                styles.statValue,
                { color: status?.selected ? theme.accent : theme.text },
              ]}>
              {status?.selected ? '启椟输入法' : '系统其他输入法'}
            </Text>
          </View>
          {status?.selectedId ? (
            <Text style={[styles.hint, { color: theme.subtext }]}>{status.selectedId}</Text>
          ) : null}
          <TouchableOpacity
            onPress={() => {
              DurnIme.openSettings();
              setMessageRefreshLater(refresh);
            }}
            style={[styles.primaryBtn, { backgroundColor: theme.primary, marginTop: 12 }]}>
            <Text style={[styles.primaryBtnText, { color: theme.onPrimary }]}>打开系统输入法设置</Text>
          </TouchableOpacity>
          <TouchableOpacity
            onPress={() => {
              DurnIme.showPicker();
              setMessageRefreshLater(refresh);
            }}
            style={[styles.secondaryBtn, { borderColor: theme.border, marginTop: 10 }]}>
            <Text style={[styles.secondaryBtnText, { color: theme.primary }]}>切换输入法</Text>
          </TouchableOpacity>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>启用步骤</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.hint, { color: theme.text, lineHeight: 22 }]}>
            1. 点「打开系统输入法设置」，在列表中找到「启椟输入法」并开启。{'\n'}
            2. 点「切换输入法」选择「启椟输入法」。{'\n'}
            3. 在任意输入框输入拼音，候选栏会展示内置词与同步语料。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>输入能力</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.hint, { color: theme.text, lineHeight: 22 }]}>
            · 拼音候选：输入拼音后点击候选或按空格上屏；右侧 › 可翻页看更多候选。{'\n'}
            · 连续输入：整句拼音优先整词；选择前缀候选后剩余拼音自动续拼。{'\n'}
            · 同步短语：输入短语触发码（如 duban），点击候选上屏。{'\n'}
            · 中英切换：底部「中 / EN」键；EN 模式即字面输入，字母、数字、符号原样上屏。{'\n'}
            · 键态：中文输入态下「中」与回车键用专属配色，英文或数字符号页恢复普通键色；按下的键有独立按压底色。{'\n'}
            · 候选排序：完全匹配优先，并结合桌面词库频次/权重与本机使用次数。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>纠错策略</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <TouchableOpacity onPress={() => onNavigate('policy')} style={styles.communityRow}>
            <Text style={[styles.communityText, { color: theme.primary }]}>近键纠错 / 主动纠错 ›</Text>
            <Text style={[styles.hint, { color: theme.subtext }]}>
              按键误击恢复 · 空格默认上屏
            </Text>
          </TouchableOpacity>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>输入</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>中文标点</Text>
            <Switch
              value={inputPrefs.chinesePunctuation}
              onValueChange={updateChinesePunctuation}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            默认半角：网址、邮箱、验证码、版本号等字面串始终原样上屏。开启后中文选词后的标点输出全角（，。？！）；英文、数字与字面串始终半角。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>外观</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.segRow}>
            {APPEARANCE_OPTIONS.map(option => {
              const active = appearanceMode === option.mode;
              return (
                <TouchableOpacity
                  key={option.mode}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  accessibilityLabel={`外观：${option.label}`}
                  onPress={() => onChangeAppearance(option.mode)}
                  style={[
                    styles.segItem,
                    {
                      backgroundColor: active ? theme.primary : theme.surface,
                      borderColor: active ? theme.primary : theme.border,
                    },
                  ]}>
                  <Text style={[styles.segText, { color: active ? theme.onPrimary : theme.text }]}>
                    {option.label}
                  </Text>
                </TouchableOpacity>
              );
            })}
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            与键盘共用同一份设置，切换立即生效。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>按键反馈</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>按键音效</Text>
            <Switch
              value={prefs.keySound}
              onValueChange={updateSound}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>按键震动</Text>
            <Switch
              value={prefs.keyHaptic}
              onValueChange={updateHaptic}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            两项独立生效并立即应用；系统静音或关闭触感时仍以系统设置为准。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>关于</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>版本</Text>
            <Text style={[styles.statValue, { color: theme.text }]}>
              {appInfo ? `${appInfo.versionName} (${appInfo.versionCode})` : '读取中…'}
            </Text>
          </View>
          <TouchableOpacity onPress={openCommunity} style={styles.communityRow}>
            <Text style={[styles.communityText, { color: theme.primary }]}>社区与反馈 ›</Text>
            <Text style={[styles.hint, { color: theme.subtext }]}>{COMMUNITY_URL}</Text>
          </TouchableOpacity>
          {notice ? (
            <Text style={[styles.hint, { color: theme.warning }]}>{notice}</Text>
          ) : null}
        </View>
      </ScrollView>
    </View>
  );
}

/**
 * 策略页：近键纠错与主动纠错。
 *
 * 两项都直接写 durn_ime 偏好，键盘侧监听并即时重建候选，不存在「只改文案不生效」：
 *  - 近键纠错：同排左右邻键的单个按键误击，按静态词频给出整串纠错候选；
 *  - 主动纠错：非法整串时纠错词占默认首位，空格 / 回车直接上屏。
 */
function PolicyScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [prefs, setPrefs] = useState<CorrectionPrefs>({
    nearKeyCorrection: true,
    proactiveCorrection: true,
  });

  const refresh = useCallback(() => {
    DurnIme.getCorrectionPrefs().then(setPrefs).catch(() => {});
  }, []);

  useEffect(() => {
    refresh();
    const sub = AppState.addEventListener('change', state => {
      if (state === 'active') refresh();
    });
    return () => sub.remove();
  }, [refresh]);

  const updateNearKey = (enabled: boolean) => {
    setPrefs(p => ({ ...p, nearKeyCorrection: enabled }));
    DurnIme.setNearKeyCorrection(enabled);
  };

  const updateProactive = (enabled: boolean) => {
    setPrefs(p => ({ ...p, proactiveCorrection: enabled }));
    DurnIme.setProactiveCorrection(enabled);
  };

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="策略" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>按键纠错</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>近键纠错</Text>
            <Switch
              value={prefs.nearKeyCorrection}
              onValueChange={updateNearKey}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            同排左右邻键的单个按键误击（zhonggup → 中国）给出整串纠错候选，
            按词典静态词频稳定排序。合法拼音、个人词库与快捷码优先级不受影响。
          </Text>
          <View style={[styles.switchRow, { marginTop: 8 }]}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>主动纠错</Text>
            <Switch
              value={prefs.proactiveCorrection}
              onValueChange={updateProactive}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            输入串明确非法时，纠错词作为默认首位，空格 / 回车直接上屏；
            关闭后纠错只作候选，需点击上屏，空格保持原文。依赖「近键纠错」开启。
          </Text>
        </View>

        <Text style={[styles.sectionTitle, { color: theme.subtext }]}>边界</Text>
        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <Text style={[styles.hint, { color: theme.text, lineHeight: 22 }]}>
            · 合法拼音（nihao / zhonggu）永不自动纠正。{'\n'}
            · 英文模式、数字符号页与九宫格不做近键纠错。{'\n'}
            · 个人词库、个人短语与显式快捷码始终排在纠错之前。{'\n'}
            · 纠错上屏不写入学习词频，避免误按被反复强化。
          </Text>
        </View>
      </ScrollView>
    </View>
  );
}

function setMessageRefreshLater(refresh: () => void) {
  setTimeout(refresh, 800);
}

function formatSyncTime(seconds: number): string {
  if (!seconds) return '尚未同步';
  const d = new Date(seconds * 1000);
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(
    d.getHours(),
  )}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

const SCOPE_LABELS: { key: string; label: string }[] = [
  { key: 'dictionary', label: '个人词库' },
  { key: 'phrases', label: '常用语' },
  { key: 'prompts', label: '提示词' },
  { key: 'preferences', label: '偏好' },
];

function CorpusScreen({ theme, onBack }: { theme: DurnTheme; onBack: () => void }) {
  const [status, setStatus] = useState<SyncStatus | null>(null);
  const [phrases, setPhrases] = useState<CorpusItem[]>([]);
  const [message, setMessage] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState<
    { id: string | null; title: string; content: string; triggerCode: string } | null
  >(null);

  const refresh = useCallback(() => {
    DurnSync.getSyncStatus().then(setStatus).catch(() => {});
    DurnSync.listCorpus('phrases', 50).then(setPhrases).catch(() => {});
  }, []);

  useEffect(() => {
    const subs: EmitterSubscription[] = [
      DeviceEventEmitter.addListener('onSyncStatusChanged', (s: SyncStatus) => setStatus(s)),
      DeviceEventEmitter.addListener(
        'onSyncResult',
        (r: { success: boolean; message: string }) => {
          setMessage(r.message);
          refresh();
        },
      ),
    ];
    refresh();
    return () => subs.forEach(s => s.remove());
  }, [refresh]);

  const doSync = useCallback(async () => {
    setBusy(true);
    setMessage(null);
    try {
      const msg = await DurnSync.syncNow();
      setMessage(msg);
    } catch (e) {
      setMessage((e as Error).message || '同步失败');
    } finally {
      setBusy(false);
      refresh();
    }
  }, [refresh]);

  const saveEditing = async (syncAfter: boolean) => {
    if (!editing) return;
    const title = editing.title.trim();
    const content = editing.content.trim();
    const trigger = editing.triggerCode.trim();
    if (!title || !content) {
      setMessage('短语标题和内容不能为空');
      return;
    }
    try {
      if (editing.id) {
        await DurnSync.updatePhrase(editing.id, title, content, trigger || null);
      } else {
        await DurnSync.addPhrase(title, content, trigger || null);
      }
      setEditing(null);
      refresh();
      if (syncAfter) await doSync();
      else setMessage('已保存到本地语料；点击「立即同步」可推送到桌面');
    } catch (e) {
      setMessage((e as Error).message || '保存失败');
    }
  };

  const online = status?.onlinePairedCount ?? 0;
  const counts = status?.counts ?? {};

  return (
    <View style={styles.flex}>
      <Header theme={theme} title="语料同步" onBack={onBack} />
      <ScrollView style={styles.flex} contentContainerStyle={styles.content}>
        {message ? (
          <Text style={[styles.statusText, { color: theme.accent }]}>{message}</Text>
        ) : null}

        <View style={[styles.card, { backgroundColor: theme.surface, borderColor: theme.border }]}>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>在线状态</Text>
            <Text style={[styles.statValue, { color: online > 0 ? theme.accent : theme.text }]}>
              {online > 0 ? `${online} 台已配对设备在线` : '没有在线的已配对设备'}
            </Text>
          </View>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>最近同步</Text>
            <Text style={[styles.statValue, { color: theme.text }]}>
              {formatSyncTime(status?.lastSyncAt ?? 0)}
            </Text>
          </View>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>记录总数</Text>
            <Text style={[styles.statValue, { color: theme.text }]}>
              {status?.totalRecords ?? 0} 条
            </Text>
          </View>
          <View style={styles.scopeCountRow}>
            {SCOPE_LABELS.map(s => (
              <View key={s.key} style={styles.scopeCount}>
                <Text style={[styles.scopeCountValue, { color: theme.text }]}>
                  {counts[s.key] ?? 0}
                </Text>
                <Text style={[styles.scopeCountLabel, { color: theme.subtext }]}>{s.label}</Text>
              </View>
            ))}
          </View>
          <View style={styles.statRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>冲突记录</Text>
            <Text
              style={[
                styles.statValue,
                { color: (status?.conflictCount ?? 0) > 0 ? theme.warning : theme.text },
              ]}>
              {status?.conflictCount ?? 0} 条 · 两份均保留
            </Text>
          </View>
          {status?.lastSyncMessage ? (
            <Text style={[styles.hint, { color: theme.subtext }]}>{status.lastSyncMessage}</Text>
          ) : null}

          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>自动同步（默认开）</Text>
            <Switch
              value={status?.autoSync ?? false}
              onValueChange={v => {
                DurnSync.setAutoSync(v);
                setStatus(s => (s ? { ...s, autoSync: v } : s));
              }}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <View style={styles.switchRow}>
            <Text style={[styles.statLabel, { color: theme.subtext }]}>接收文件前确认（默认关）</Text>
            <Switch
              value={status?.receiveConfirmation ?? false}
              onValueChange={v => {
                DurnSync.setReceiveConfirmation(v);
                setStatus(s => (s ? { ...s, receiveConfirmation: v } : s));
              }}
              trackColor={{ true: theme.primary, false: theme.border }}
              thumbColor={theme.onPrimary}
            />
          </View>
          <Text style={[styles.hint, { color: theme.subtext }]}>
            已配对设备互相信任：语料与剪贴板历史静默同步，不再逐次确认；该开关只控制文件接收。
          </Text>

          {(status?.pendingSyncCount ?? 0) > 0 ? (
            <View style={[styles.pendingCard, { borderColor: theme.accent }]}>
              <Text style={[styles.statValue, { color: theme.text }]}>
                收到 {status?.pendingSyncPeer} 的 {status?.pendingSyncCount} 条记录
              </Text>
              <Text style={[styles.hint, { color: theme.subtext }]}>
                合并会按冲突策略保留两份，不会静默覆盖本地。
              </Text>
              <View style={styles.pendingBtnRow}>
                <TouchableOpacity
                  onPress={() => {
                    DurnSync.confirmPendingSync(false).then(m => setMessage(m)).catch(() => {});
                    refresh();
                  }}>
                  <Text style={[styles.dialogBtn, { color: theme.subtext }]}>忽略</Text>
                </TouchableOpacity>
                <TouchableOpacity
                  onPress={() => {
                    DurnSync.confirmPendingSync(true).then(m => setMessage(m)).catch(() => {});
                    refresh();
                  }}>
                  <Text style={[styles.dialogBtn, { color: theme.primary }]}>合并到本地</Text>
                </TouchableOpacity>
              </View>
            </View>
          ) : null}

          <TouchableOpacity
            onPress={doSync}
            disabled={busy}
            style={[
              styles.primaryBtn,
              { backgroundColor: busy ? theme.border : theme.primary },
            ]}>
            <Text style={[styles.primaryBtnText, { color: theme.onPrimary }]}>{busy ? '同步中…' : '立即同步'}</Text>
          </TouchableOpacity>
        </View>

        <View style={styles.sectionHeaderRow}>
          <Text style={[styles.sectionTitle, { color: theme.subtext, marginBottom: 0 }]}>
            常用语（两端语料）
          </Text>
          <TouchableOpacity
            onPress={() => setEditing({ id: null, title: '', content: '', triggerCode: '' })}>
            <Text style={[styles.diagnosticBtn, { color: theme.primary }]}>新建短语</Text>
          </TouchableOpacity>
        </View>
        {phrases.length === 0 ? (
          <Text style={[styles.muted, { color: theme.subtext }]}>
            暂无短语。可在桌面端添加，或点「新建短语」创建后同步到桌面。
          </Text>
        ) : (
          phrases.map(p => (
            <TouchableOpacity
              key={p.id}
              style={[styles.phraseCard, { backgroundColor: theme.surface, borderColor: theme.border }]}
              onPress={() =>
                setEditing({
                  id: p.id,
                  title: p.title,
                  content: p.preview,
                  triggerCode: p.triggerCode ?? '',
                })
              }
              activeOpacity={0.7}>
              <Text style={[styles.phraseTitle, { color: theme.text }]}>{p.title}</Text>
              <Text style={[styles.phrasePreview, { color: theme.subtext }]} numberOfLines={2}>
                {p.preview}
              </Text>
              <Text style={[styles.phraseMeta, { color: theme.subtext }]}>
                {p.triggerCode ? `触发码 ${p.triggerCode} · ` : ''}
                来自 {p.deviceID.slice(0, 8)} · {formatSyncTime(p.updatedAt)}
              </Text>
            </TouchableOpacity>
          ))
        )}
      </ScrollView>

      {editing ? (
        <View style={styles.dialogOverlay}>
          <View style={[styles.dialogCard, { backgroundColor: theme.surface, borderColor: theme.border }]}>
            <Text style={[styles.dialogTitle, { color: theme.text }]}>
              {editing.id ? '编辑短语' : '新建短语'}
            </Text>
            <TextInput
              value={editing.title}
              onChangeText={v => setEditing(e => (e ? { ...e, title: v } : e))}
              placeholder="标题（如：督办）"
              placeholderTextColor={theme.subtext}
              style={[styles.codeInput, { color: theme.text, borderColor: theme.border }]}
            />
            <TextInput
              value={editing.content}
              onChangeText={v => setEditing(e => (e ? { ...e, content: v } : e))}
              placeholder="短语内容"
              placeholderTextColor={theme.subtext}
              multiline
              style={[
                styles.codeInput,
                styles.textarea,
                { color: theme.text, borderColor: theme.border },
              ]}
            />
            <TextInput
              value={editing.triggerCode}
              onChangeText={v => setEditing(e => (e ? { ...e, triggerCode: v } : e))}
              placeholder="触发拼音（可选，如 duban）"
              placeholderTextColor={theme.subtext}
              autoCapitalize="none"
              autoCorrect={false}
              style={[styles.codeInput, { color: theme.text, borderColor: theme.border }]}
            />
            <View style={styles.dialogBtnRow}>
              <TouchableOpacity onPress={() => setEditing(null)}>
                <Text style={[styles.dialogBtn, { color: theme.subtext }]}>取消</Text>
              </TouchableOpacity>
              <TouchableOpacity onPress={() => saveEditing(false)}>
                <Text style={[styles.dialogBtn, { color: theme.text }]}>仅保存</Text>
              </TouchableOpacity>
              <TouchableOpacity onPress={() => saveEditing(true)}>
                <Text style={[styles.dialogBtn, { color: theme.primary }]}>保存并同步</Text>
              </TouchableOpacity>
            </View>
          </View>
        </View>
      ) : null}
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1 },
  flex: { flex: 1 },
  content: { padding: 16, paddingBottom: 40 },
  brandRow: { marginBottom: 16 },
  brand: { fontSize: 26, fontWeight: '700' },
  brandSub: { fontSize: 13, marginTop: 2 },
  card: {
    borderRadius: 14,
    borderWidth: 1,
    padding: 16,
    marginBottom: 20,
  },
  cardTitle: { fontSize: 15, fontWeight: '600', marginBottom: 10 },
  idList: { gap: 8 },
  idRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center' },
  idLabel: { fontSize: 13 },
  idValue: { fontSize: 13, fontWeight: '500' },
  pairCodeWrap: { flexDirection: 'row', alignItems: 'center' },
  copyBtn: {
    borderWidth: 1,
    borderRadius: 8,
    paddingHorizontal: 10,
    paddingVertical: 4,
    marginLeft: 8,
  },
  copyBtnText: { fontSize: 12, fontWeight: '600' },
  copyFeedback: { fontSize: 12, marginTop: 8 },
  hint: { fontSize: 11, marginTop: 10 },
  muted: { fontSize: 13, marginTop: 8 },
  grid: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between' },
  pageTile: {
    width: '48%',
    borderRadius: 14,
    borderWidth: 1,
    padding: 16,
    marginBottom: 12,
    minHeight: 84,
    justifyContent: 'center',
  },
  pageTitle: { fontSize: 15, fontWeight: '600', marginBottom: 4 },
  pageDesc: { fontSize: 12 },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingVertical: 14,
    borderBottomWidth: 1,
  },
  backBtn: { marginRight: 10 },
  backText: { fontSize: 15, fontWeight: '500' },
  headerTitle: { fontSize: 17, fontWeight: '600' },
  placeholder: {
    margin: 16,
    borderRadius: 14,
    borderWidth: 1,
    padding: 24,
    alignItems: 'center',
  },
  placeholderTitle: { fontSize: 18, fontWeight: '600', marginBottom: 6 },
  placeholderDesc: { fontSize: 13, textAlign: 'center', marginBottom: 14 },
  placeholderTag: { fontSize: 13, fontWeight: '500' },
  sectionTitle: { fontSize: 12, marginBottom: 10 },
  peerCard: {
    borderRadius: 12,
    borderWidth: 1,
    padding: 14,
    marginBottom: 10,
  },
  peerName: { fontSize: 15, fontWeight: '600', marginBottom: 4 },
  peerMeta: { fontSize: 12 },
  statusText: { fontSize: 13, marginBottom: 12, fontWeight: '500' },
  diagnosticRow: { flexDirection: 'row', marginTop: 10, gap: 18 },
  diagnosticBtn: { fontSize: 13, fontWeight: '600' },
  dialogOverlay: {
    ...StyleSheet.absoluteFillObject,
    backgroundColor: 'rgba(0,0,0,0.45)',
    justifyContent: 'center',
    alignItems: 'center',
    padding: 24,
  },
  dialogCard: {
    width: '100%',
    borderRadius: 14,
    borderWidth: 1,
    padding: 18,
  },
  dialogTitle: { fontSize: 16, fontWeight: '600', marginBottom: 8 },
  codeInput: {
    borderWidth: 1,
    borderRadius: 10,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 15,
    marginBottom: 16,
  },
  dialogBtnRow: { flexDirection: 'row', justifyContent: 'flex-end', gap: 24 },
  dialogBtn: { fontSize: 15, fontWeight: '600' },
  // 设备与配对：按天分组的连接/授权/同步日志
  logDayTitle: { fontSize: 13, fontWeight: '600', marginBottom: 2 },
  logRow: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    paddingTop: 8,
    marginTop: 8,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  logTime: { fontSize: 12, width: 44, marginTop: 1 },
  logMeta: { fontSize: 12, lineHeight: 17 },
  logReason: { fontSize: 11, marginTop: 2 },
  // 语料同步页
  statRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: 10,
  },
  statLabel: { fontSize: 13 },
  statValue: { fontSize: 13, fontWeight: '500' },
  scopeCountRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    marginVertical: 6,
    marginBottom: 14,
  },
  scopeCount: { alignItems: 'center', flex: 1 },
  scopeCountValue: { fontSize: 20, fontWeight: '700' },
  scopeCountLabel: { fontSize: 11, marginTop: 2 },
  switchRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginTop: 6,
    marginBottom: 14,
  },
  segRow: {
    flexDirection: 'row',
    gap: 8,
    marginBottom: 12,
  },
  segItem: {
    flex: 1,
    borderRadius: 10,
    borderWidth: 1,
    paddingVertical: 10,
    alignItems: 'center',
  },
  segText: { fontSize: 14, fontWeight: '600' },
  communityRow: {
    marginTop: 10,
    paddingTop: 10,
  },
  communityText: { fontSize: 14, fontWeight: '600' },
  primaryBtn: {
    borderRadius: 10,
    paddingVertical: 12,
    alignItems: 'center',
  },
  primaryBtnText: { fontSize: 15, fontWeight: '600' },
  secondaryBtn: {
    borderRadius: 10,
    borderWidth: 1,
    paddingVertical: 11,
    alignItems: 'center',
  },
  secondaryBtnText: { fontSize: 15, fontWeight: '600' },
  sectionHeaderRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginTop: 8,
    marginBottom: 10,
  },
  phraseCard: {
    borderRadius: 12,
    borderWidth: 1,
    padding: 14,
    marginBottom: 10,
  },
  phraseTitle: { fontSize: 15, fontWeight: '600', marginBottom: 4 },
  phrasePreview: { fontSize: 13, marginBottom: 6 },
  phraseMeta: { fontSize: 11 },
  textarea: { minHeight: 88, textAlignVertical: 'top' },
  // 隔空传送：发送按钮缩小后贴在多行输入框右下角（蓝色描边、透明填充）。
  textareaWrap: { position: 'relative', marginBottom: 16 },
  textareaWithSend: { paddingBottom: 44 },
  textareaSendBtn: {
    position: 'absolute',
    right: 8,
    bottom: 8,
    borderWidth: 1,
    borderRadius: 8,
    paddingHorizontal: 10,
    paddingVertical: 5,
    backgroundColor: 'transparent',
  },
  textareaSendText: { fontSize: 12, fontWeight: '600' },
  // 发送文件：与发送文本同款的框内布局（左上选择、右下发送）。
  filePickBox: { position: 'relative', minHeight: 88, paddingBottom: 44, marginBottom: 0 },
  filePickItem: { fontSize: 13, marginTop: 6 },
  pendingCard: {
    borderWidth: 1,
    borderRadius: 10,
    padding: 12,
    marginBottom: 14,
  },
  pendingBtnRow: {
    flexDirection: 'row',
    justifyContent: 'flex-end',
    gap: 24,
    marginTop: 10,
  },
  progressTrack: {
    height: 6,
    borderRadius: 3,
    overflow: 'hidden',
    marginTop: 10,
  },
  progressFill: { height: 6, borderRadius: 3 },
  transcriptText: { fontSize: 18, lineHeight: 26, marginBottom: 10 },
});
