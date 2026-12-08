package com.durn.mobile.ime

import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.text.SpannableString
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.view.MotionEvent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.inputmethodservice.InputMethodService
import android.media.AudioManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.durn.mobile.R
import com.durn.mobile.asr.DurnAsrBackend
import java.util.concurrent.Executors

/**
 * 启椟输入法（原生 InputMethodService，非 RN）。
 *
 * - QWERTY 拼音 → 本地语料候选（内置基础词 + 同步 dictionary）→ 点击/空格上屏；
 *   同步 phrases 通过 triggerCode 召回；中/英一键切换。
 * - 数字键盘：⌫ 固定右上角，底部「123 / ABC」切换。
 * - 折叠屏/平板：宽度 ≥ 600dp 时按 Gboard 方式左右分栏，中间留空便于双手输入。
 * - 默认开启按键震动与系统按键音。
 * - 品牌图标使用 Durn 官方图标。
 */
class DurnImeService : InputMethodService() {
    private lateinit var candidateBar: LinearLayout
    private lateinit var composeLabel: TextView
    private lateinit var keyboardHost: LinearLayout
    private lateinit var modeKey: TextView
    private lateinit var layoutKey: TextView
    private lateinit var micKey: TextView
    // 候选行控件：品牌/设置按钮在 26 键布局下移入 z 行左侧空白，候选行只留拼音与候选。
    private lateinit var brandIcon: ImageView
    private lateinit var settingsKey: TextView
    private lateinit var candidateScroll: HorizontalScrollView
    private lateinit var moreKey: TextView

    private val composing = StringBuilder()
    private val main = Handler(Looper.getMainLooper())
    private var rootView: View? = null
    private var english = false
    private var numeric = false
    private var split = false
    private var shiftOn = false
    private var shiftLocked = false
    private var lastShiftTap = 0L
    // 折叠外屏（窄屏）中文默认九宫格；可一键切换 26 键。大屏始终 26 键分栏。
    private var t9 = true
    private var candidates: List<ImeCandidate> = emptyList()
    private var lastRefreshMs = 0L

    /** 候选查询后台串行执行：native 查询 / 语料注入 / 前缀回退都不在输入线程做。 */
    private val candidateExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-ime-candidates").apply { isDaemon = true }
    }

    /** 候选请求代号：仅渲染与最新一次请求匹配的结果，快速输入时丢弃过期结果。 */
    private var candidateGen = 0
    private var dark = false

    private val prefs by lazy { getSharedPreferences("durn_ime", Context.MODE_PRIVATE) }
    private var prefsListener: SharedPreferences.OnSharedPreferenceChangeListener? = null
    private val audio: AudioManager? by lazy {
        getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    }

    // 语音输入状态（麦克风键触发，转写完成后直接上屏到当前输入框）
    private var micActive = false
    private var micGeneration = 0
    private var micConnection: InputConnection? = null

    // 语音输入面板：点击语音后整个键盘容器切换为录音状态（参考 yuelilibrary composer）。
    private var voiceTranscriptView: TextView? = null
    private var voiceWaveBars: List<View> = emptyList()
    private var voiceWaveAnimators: List<ValueAnimator> = emptyList()

    // 启动提示：3 秒演示后不再显示（本次键盘会话内）。
    private var introVisible = false
    private var introGeneration = 0

    private val bg: Int get() = if (dark) Color.parseColor("#17191E") else Color.parseColor("#E9EBF0")
    private val keyBg: Int get() = if (dark) Color.parseColor("#2C2F36") else Color.WHITE
    private val funcKeyBg: Int get() = if (dark) Color.parseColor("#3A3D44") else Color.parseColor("#D5D9E0")
    private val keyText: Int get() = if (dark) Color.parseColor("#F2F3F7") else Color.parseColor("#1C1C1E")
    private val subText: Int get() = if (dark) Color.parseColor("#9AA0AA") else Color.parseColor("#6B7280")
    private val accent: Int = Color.parseColor("#2563EB")

    /** 全角标点只在「中文模式 + 中文标点开关开启」时生效；英文与数字始终半角。 */
    private val fullWidthPunctuation: Boolean
        get() = PunctuationMap.fullWidth(english, prefs.getBoolean("chinese_punctuation", true))

    override fun onCreate() {
        super.onCreate()
        // 中英模式跨进程保留：重进应用/输入法被回收后不无故退回中文。
        english = prefs.getBoolean("input_english", false)
        // 「中文标点」开关在键盘展开时改动也要立刻生效，不能等下次弹键盘。
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key == "chinese_punctuation" && ::keyboardHost.isInitialized && !micActive) {
                main.post {
                    buildKeyboard()
                    refreshCandidates()
                }
            }
        }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        prefsListener = listener
    }

    override fun onCreateInputView(): View {
        // 模型就绪后提前加载 recognizer，避免首次语音因加载模型丢前几秒。
        DurnAsrBackend.warmUp(this)
        // 键盘弹出即后台预热词库（native 引擎 + 语料），避免首次按键 ~500ms 冷启动。
        ImeLexicon.warmUp(this)
        dark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
            setPadding(dp(4), dp(6), dp(4), dp(8))
            isHapticFeedbackEnabled = true
            isSoundEffectsEnabled = true
        }

        candidateBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val candidateRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        brandIcon = ImageView(this).apply {
            setImageResource(R.drawable.durn_brand)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(4), dp(5), dp(6), dp(5))
            contentDescription = "启椟 Durn"
        }
        candidateRow.addView(
            brandIcon,
            LinearLayout.LayoutParams(dp(34), LinearLayout.LayoutParams.MATCH_PARENT),
        )
        // 图标旁的设置按钮：点击跳转启椟 App 的键盘设置页（durn://keyboard）。
        settingsKey = TextView(this).apply {
            text = "⚙"
            textSize = 17f
            gravity = Gravity.CENTER
            setTextColor(subText)
            isClickable = true
            isFocusable = false
            contentDescription = "启椟设置"
            setOnClickListener { openSettings() }
        }
        candidateRow.addView(
            settingsKey,
            LinearLayout.LayoutParams(dp(32), LinearLayout.LayoutParams.MATCH_PARENT),
        )
        candidateScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(candidateBar)
            // 翻页引导 › 的高亮跟随滚动位置实时更新。
            setOnScrollChangeListener { _, _, _, _, _ -> updateMoreKey() }
        }
        candidateRow.addView(
            candidateScroll,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f),
        )
        // 语音状态文本（仅语音输入时显示）；常规输入由右侧 › 引导取代。
        composeLabel = TextView(this).apply {
            setTextColor(subText)
            textSize = 12f
            gravity = Gravity.CENTER_VERTICAL or Gravity.END
            maxLines = 1
            setPadding(dp(6), 0, dp(8), 0)
        }
        candidateRow.addView(
            composeLabel,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.MATCH_PARENT),
        )
        // 更多候选引导：还有候选可向右翻时高亮，点击向右翻一页。
        moreKey = TextView(this).apply {
            text = "›"
            textSize = 22f
            gravity = Gravity.CENTER
            isClickable = true
            contentDescription = "更多候选"
            setOnClickListener {
                playKeyFeedback()
                candidateScroll.smoothScrollBy(candidateScroll.width, 0)
                main.postDelayed({ updateMoreKey() }, 220)
            }
        }
        candidateRow.addView(
            moreKey,
            LinearLayout.LayoutParams(dp(30), LinearLayout.LayoutParams.MATCH_PARENT),
        )
        root.addView(
            candidateRow,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(46)),
        )

        keyboardHost = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(
            keyboardHost,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT),
        )

        if (micActive) showVoicePanel() else buildKeyboard()
        rootView = root
        updateCandidateChrome()
        if (!micActive) showIntroBriefly()
        return root
    }

    /** 启动时显示「启椟拼音 · 输入拼音后点击候选上屏」提示，3 秒后自动消失。 */
    private fun showIntroBriefly() {
        introVisible = true
        val gen = ++introGeneration
        renderCandidates()
        main.postDelayed({
            if (gen == introGeneration) {
                introVisible = false
                renderCandidates()
            }
        }, 3000)
    }

    /** 打开启椟 App 键盘设置页；深链不可用时回退到 App 主界面。 */
    private fun openSettings() {
        Log.i("DurnIme", "openSettings: tap")
        val deepLink = Intent(Intent.ACTION_VIEW, Uri.parse("durn://keyboard")).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            // 限定只跳本应用，避免未知 scheme 被系统选择器或其它应用接住后静默失败。
            setPackage(packageName)
        }
        val resolved = packageManager.queryIntentActivities(deepLink, 0)
        Log.i("DurnIme", "openSettings: deep link targets=${resolved.map { it.activityInfo.name }}")
        val launched = runCatching {
            startActivity(deepLink)
            true
        }.getOrElse {
            Log.w("DurnIme", "openSettings: deep link failed", it)
            false
        }
        if (launched) return
        runCatching {
            val fallback = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            if (fallback == null) {
                Log.e("DurnIme", "openSettings: no launch intent for $packageName")
                return@runCatching
            }
            startActivity(fallback)
            Log.i("DurnIme", "openSettings: fallback launched")
        }.onFailure {
            Log.e("DurnIme", "openSettings: fallback failed", it)
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // 折叠屏展开 / 旋转后按新宽度重新决定是否左右分栏。
        if (::keyboardHost.isInitialized) setInputView(onCreateInputView())
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        composing.setLength(0)
        candidates = emptyList()
        if (::candidateBar.isInitialized) refreshCandidates()
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        // onStartInputView 每次弹键盘必调；预热放这里（onCreateInputView 在视图复用时可能不触发）。
        DurnAsrBackend.warmUp(this)
        ImeLexicon.warmUp(this)
        // 切换目标输入框时清空未上屏的拼音，避免把旧组合带到新输入框。
        composing.setLength(0)
        candidates = emptyList()
        if (::candidateBar.isInitialized) showIntroBriefly()
    }

    override fun onFinishInput() {
        super.onFinishInput()
        // 切换输入框/收起键盘时结束组合态，避免旧拼音残留在上一個输入框里。
        currentInputConnection?.finishComposingText()
        composing.setLength(0)
        candidates = emptyList()
    }

    // MARK: - 键盘布局

    private fun buildKeyboard() {
        keyboardHost.removeAllViews()
        split = shouldSplit()
        when {
            split -> buildSplitLayout()
            isT9Mode() -> buildT9Layout()
            else -> buildFullLayout()
        }
        keyboardHost.addView(bottomRow())
        updateCandidateChrome()
    }

    /** 九宫格仅在窄屏（折叠外屏）中文非数字模式生效。 */
    private fun isT9Mode(): Boolean = !split && !english && !numeric && t9

    /**
     * Gboard 在平板/展开的折叠屏上使用左右分栏；这里以 600dp 为阈值。
     * 折叠状态的外屏宽度通常 < 600dp，自动回到整幅键盘。
     */
    private fun shouldSplit(): Boolean {
        val dm = resources.displayMetrics
        return dm.widthPixels / dm.density >= 600f
    }

    private fun buildFullLayout() {
        // 整幅每行总权重统一为 11：主键 weight=1 等宽，退格/错位空白占剩余格。
        if (!numeric) {
            val row1 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (ch in "qwertyuiop") row1.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            // 删除键固定在键盘右上角，占一格（与字母键等宽）。
            row1.addView(backspaceKey(1.0f))
            keyboardHost.addView(row1)
            // 字母区占满整幅，回车键统一放在底部功能行。
            val letters = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            // 物理键盘错位：asdfghjkl 右移半格，zxcvbnm 再右移半格（Z 落 A、S 中间）。
            letters.addView(letterRow("asdfghjkl", KeyboardGeometry.FULL_R2_LEAD, KeyboardGeometry.FULL_R2_TRAIL))
            letters.addView(thirdLetterRowFull())
            keyboardHost.addView(letters)
        } else {
            keyboardHost.addView(numericTopRow("1234567890"))
            val symbolRows = PunctuationMap.fullRows(fullWidthPunctuation)
            keyboardHost.addView(charRow(symbolRows[0], 1f))
            keyboardHost.addView(charRow(symbolRows[1], 1f))
        }
    }

    /** 整幅第三行：总权重 11，左移一格起（Z 落 A、S 中间），7 字母等宽。 */
    private fun thirdLetterRowFull(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        // 品牌键 / Shift 只占左侧一格错位空白，z 从第二格起（与标准键盘一致）。
        if (english) {
            row.addView(shiftKey(KeyboardGeometry.FULL_R3_LEAD))
        } else {
            row.addView(brandCluster(), LinearLayout.LayoutParams(0, dp(52), KeyboardGeometry.FULL_R3_LEAD))
        }
        for (ch in "zxcvbnm") row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), KeyboardGeometry.FULL_R3_TRAIL))
        return row
    }

    /** 折叠外屏九宫格（T9）布局：3 列数字 + 右侧功能列。 */
    private fun buildT9Layout() {
        keyboardHost.addView(
            t9Row(
                listOf(
                    t9KeyView("符", "") { numeric = true; buildKeyboard(); refreshCandidates() },
                    t9KeyView("2", "abc") { onT9Digit('2') },
                    t9KeyView("3", "def") { onT9Digit('3') },
                    backspaceKey(1f),
                ),
            ),
        )
        keyboardHost.addView(
            t9Row(
                listOf(
                    t9KeyView("4", "ghi") { onT9Digit('4') },
                    t9KeyView("5", "jkl") { onT9Digit('5') },
                    t9KeyView("6", "mno") { onT9Digit('6') },
                    keyView("空格", 1f, 15f, sound = AudioManager.FX_KEYPRESS_SPACEBAR) { onSpace() },
                ),
            ),
        )
        keyboardHost.addView(
            t9Row(
                listOf(
                    t9KeyView("7", "pqrs") { onT9Digit('7') },
                    t9KeyView("8", "tuv") { onT9Digit('8') },
                    t9KeyView("9", "wxyz") { onT9Digit('9') },
                    keyView("↵", 1f, 20f, sound = AudioManager.FX_KEYPRESS_RETURN) { onEnter() },
                ),
            ),
        )
    }

    private fun t9Row(keys: List<View>): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        keys.forEach { row.addView(it) }
        return row
    }

    /** 九宫格键：数字大号在上、对应字母小号在下。 */
    /** 九宫格键：数字大号在上、对应字母小号灰色在下（最佳实践双行键帽）。 */
    private fun t9KeyView(digit: String, letters: String, onTap: () -> Unit): View {
        if (letters.isEmpty()) return keyView(digit, 1f, 18f, isFunction = true) { onTap() }
        val label = SpannableString("$digit\n$letters").apply {
            setSpan(AbsoluteSizeSpan(20, true), 0, digit.length, 0)
            setSpan(AbsoluteSizeSpan(11, true), digit.length + 1, length, 0)
            setSpan(ForegroundColorSpan(subText), digit.length + 1, length, 0)
        }
        return keyView(label, 1f, 18f) { onTap() }
    }

    private fun onT9Digit(digit: Char) {
        composing.append(digit)
        syncComposing()
        refreshCandidates()
    }

    private fun buildSplitLayout() {
        // 分栏每半的字母/数字/符号行总权重统一为 6：主键 weight=1 等宽，
        // 错位空白与功能键占剩余格，保证所有主键严格等宽（Gboard 格子法）。
        val container = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val left = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val right = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        if (!numeric) {
            // 左半按物理键盘标准错位：qwert 从最左起、asdfg 整体右移半格、
            // zxcvb 再右移半格（Z 正好落在 A、S 中间）。每行总权重固定 6，主键等宽。
            left.addView(letterRow("qwert", KeyboardGeometry.SPLIT_L1_LEAD, KeyboardGeometry.SPLIT_L1_TRAIL))
            left.addView(letterRow("asdfg", KeyboardGeometry.SPLIT_L2_LEAD, KeyboardGeometry.SPLIT_L2_TRAIL))
            if (english) {
                val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                row.addView(shiftKey(KeyboardGeometry.SPLIT_L3_LEAD))
                for (ch in "zxcvb") row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
                left.addView(row)
            } else {
                val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                row.addView(brandCluster(), LinearLayout.LayoutParams(0, dp(52), KeyboardGeometry.SPLIT_L3_LEAD))
                for (ch in "zxcvb") row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
                left.addView(row)
            }

            // 右半第一行：5 字母 + 退格（一格宽），总权重 6，字母键与左半等宽。
            val rightTop = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (ch in "yuiop") rightTop.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            rightTop.addView(backspaceKey(KeyboardGeometry.SPLIT_RT_TRAIL))
            right.addView(rightTop)
            // 回车跨二、三行：lowerRows : 回车 = 5 : 1，回车与字母键同宽（一格）。
            // lowerRows 内每行总权重 = 5；hjkl 左移使 H 落在 Y、U 之间并偏向 Y 一侧，
            // nm 行对应左移，逗号后「标点」键切数字符号页。
            val lowerRows = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            lowerRows.addView(letterRow("hjkl", KeyboardGeometry.SPLIT_RL2_LEAD, KeyboardGeometry.SPLIT_RL2_TRAIL))
            val lastRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            lastRow.addView(View(this), LinearLayout.LayoutParams(0, dp(52), KeyboardGeometry.SPLIT_RL3_LEAD))
            for (ch in "nm") lastRow.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            val comma = PunctuationMap.comma(fullWidthPunctuation)
            lastRow.addView(keyView(comma, 1f) { onSymbol(comma) })
            // 标点键：与底行「123」同效，切换到数字符号键盘面。
            lastRow.addView(
                keyView("标点", 1f, 14f, isFunction = true) {
                    numeric = true
                    buildKeyboard()
                    refreshCandidates()
                },
            )
            lastRow.addView(View(this), LinearLayout.LayoutParams(0, dp(52), KeyboardGeometry.SPLIT_RL3_TRAIL))
            lowerRows.addView(lastRow)
            val lower = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            lower.addView(
                lowerRows,
                LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, KeyboardGeometry.SPLIT_LOWER_TOTAL),
            )
            lower.addView(enterKey(KeyboardGeometry.ENTER_WEIGHT))
            right.addView(lower)
        } else {
            // 数字/符号行也按总权重 6 等宽：5 键 + 一格空白（右半首行由退格占该格）。
            val (leftSymbols, rightSymbols) = PunctuationMap.splitRows(fullWidthPunctuation)
            left.addView(numericRow("12345", 1f))
            left.addView(charRow(leftSymbols[0], 1f))
            left.addView(charRow(leftSymbols[1], 1f))
            right.addView(numericTopRow("67890"))
            right.addView(charRow(rightSymbols[0], 1f))
            right.addView(charRow(rightSymbols[1], 1f))
        }
        container.addView(left, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        // 中缝仅留空白间隔（去掉「分栏」竖条与色块）。
        container.addView(View(this), LinearLayout.LayoutParams(dp(22), 1))
        container.addView(right, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        keyboardHost.addView(container)
    }

    /**
     * z 行左侧空白里的「Durn 图标 + ⚙ 设置」压缩按钮组。
     * 只占原本的空 spacer 权重，字母键位与大小完全不变；按钮允许压缩变形。
     */
    /**
     * z 行左侧空白里的 Durn 品牌图标（压缩按钮）。
     * 只占原本的空 spacer 权重，字母键位与大小完全不变；⚙ 设置键在底行空格与语音之间。
     */
    private fun brandCluster(): View {
        return ImageView(this).apply {
            setImageResource(R.drawable.durn_brand)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(2), dp(8), dp(2), dp(8))
            contentDescription = "启椟 Durn"
            background = GradientDrawable().apply {
                setColor(funcKeyBg)
                cornerRadius = dp(8).toFloat()
            }
            setOnClickListener { playKeyFeedback(); openSettings() }
        }
    }

    /** 候选行显隐：26 键字母布局时品牌图标下移 z 行；⚙ 固定在底行；语音时只显示语音状态。 */
    private fun updateCandidateChrome() {
        val letterLayout = !numeric && !isT9Mode()
        brandIcon.visibility = if (letterLayout) View.GONE else View.VISIBLE
        settingsKey.visibility = View.GONE
        composeLabel.visibility = if (micActive) View.VISIBLE else View.GONE
        moreKey.visibility = if (micActive) View.GONE else View.VISIBLE
        updateMoreKey()
    }

    /** › 引导：右侧还有候选可翻时高亮，到底后变淡。 */
    private fun updateMoreKey() {
        val content = candidateScroll.getChildAt(0)
        val remain = if (content != null) content.width - candidateScroll.width - candidateScroll.scrollX else 0
        val more = remain > dp(8)
        moreKey.setTextColor(if (more) accent else subText)
        moreKey.alpha = if (more) 1f else 0.35f
    }

    /** 无删除键的字母行。 */
    private fun letterRow(letters: String, leftSpacer: Float, rightSpacer: Float): View {        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        if (leftSpacer > 0f) {
            row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), leftSpacer))
        }
        for (ch in letters) {
            row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        }
        if (rightSpacer > 0f) {
            row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), rightSpacer))
        }
        return row
    }

    /** 英文大写状态下键帽显示大写，其余为小写（中文拼音）。 */
    private fun letterLabel(ch: Char): String =
        if (english && shiftOn) ch.uppercaseChar().toString() else ch.toString()

    /** 英文模式的 Shift 大写键（第三行左侧），激活时高亮。 */
    private fun shiftKey(weight: Float): TextView {
        val tv = keyView(if (shiftLocked) "⬆" else "⇧", weight, 20f, isFunction = true) { onShift() }
        if (shiftOn) tv.setTextColor(accent)
        return tv
    }

    /** Shift：单击单发大写，快速双击锁定大写（⬆），锁定后单击解除。 */
    private fun onShift() {
        val now = SystemClock.uptimeMillis()
        val doubleTap = now - lastShiftTap < 350
        lastShiftTap = now
        when {
            shiftLocked -> {
                shiftLocked = false
                shiftOn = false
            }
            doubleTap && shiftOn -> shiftLocked = true
            else -> shiftOn = !shiftOn
        }
        buildKeyboard()
        refreshCandidates()
    }

    /** 数字首行：1–0，删除键在右上角（一格宽，与数字键等宽）。 */
    private fun numericTopRow(digits: String): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in digits) {
            row.addView(keyView(ch.toString(), 1f, 20f) { onSymbol(ch.toString()) })
        }
        row.addView(backspaceKey(1.0f))
        return row
    }

    /** 数字行；rightPad 为右侧补白权重，用于把该行补齐到统一总权重（等宽）。 */
    private fun numericRow(digits: String, rightPad: Float = 0f): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in digits) {
            row.addView(keyView(ch.toString(), 1f, 20f) { onSymbol(ch.toString()) })
        }
        if (rightPad > 0f) row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), rightPad))
        return row
    }

    /** 符号行；rightPad 为右侧补白权重，用于把该行补齐到统一总权重（等宽）。 */
    private fun charRow(symbols: String, rightPad: Float = 0f): LinearLayout {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in symbols) {
            row.addView(keyView(ch.toString(), 1f, 18f) { onSymbol(ch.toString()) })
        }
        if (rightPad > 0f) row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), rightPad))
        return row
    }

    private fun bottomRow(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        modeKey = keyView(if (english) "EN" else "中", 1.2f, 15f, isFunction = true) {
            // 切模式前先把未上屏拼音原样落字；否则旧组合会留在输入框里，
            // 首次空格/英文输入会把它顶掉或拼进英文，表现为「切了模式还带着中文状态」。
            if (composing.isNotEmpty()) {
                commitRawComposing()
            } else {
                currentInputConnection?.finishComposingText()
            }
            english = !english
            prefs.edit().putBoolean("input_english", english).apply()
            shiftOn = false
            shiftLocked = false
            modeKey.text = if (english) "EN" else "中"
            composing.setLength(0)
            candidates = emptyList()
            buildKeyboard()
            refreshCandidates()
        }
        row.addView(modeKey)
        // 窄屏中文：底行提供「9键 / 26键」切换。
        if (!split && !english && !numeric) {
            row.addView(
                keyView(if (t9) "26键" else "9键", 1.0f, 13f, isFunction = true) {
                    t9 = !t9
                    composing.setLength(0)
                    buildKeyboard()
                    refreshCandidates()
                },
            )
        }
        layoutKey = keyView(if (numeric) "ABC" else "123", 1.2f, 15f, isFunction = true) {
            numeric = !numeric
            buildKeyboard()
            refreshCandidates()
        }
        row.addView(layoutKey)
        // 分栏字母布局：回车上移到 l / ， 右侧跨行，底行余量加宽空格。
        // 语音缩短、设置键放在空格与语音之间；总权重不变，中/123 等键宽保持原样。
        row.addView(
            keyView("空格", if (split && !numeric) 4.4f else 3.1f, 15f, sound = AudioManager.FX_KEYPRESS_SPACEBAR) { onSpace() },
        )
        row.addView(keyView("⚙", 0.9f, 15f, isFunction = true) { openSettings() })
        micKey = keyView("语音", 1.8f, 14f, isFunction = true) { onMic() }
        row.addView(micKey)
        // 回车：分栏字母布局在右侧字母区跨行显示；九宫格已在网格内自带 ↵。
        if (!isT9Mode() && !(split && !numeric)) row.addView(enterKey(1.3f))
        return row
    }

    /** 回车键（底部功能行），与普通键同色。 */
    private fun enterKey(weight: Float): TextView {
        val tv = KeyTextView(this).apply {
            text = "↵"
            gravity = Gravity.CENTER
            setTextColor(keyText)
            textSize = 24f
            isClickable = true
            isFocusable = false
            // 与其它按键一致：统一由 playKeyFeedback 播放，避免系统默认音叠音。
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            elevation = dp(1).toFloat()
            background = RippleDrawable(
                ColorStateList.valueOf(Color.argb(60, 37, 99, 235)),
                rounded(keyBg),
                null,
            )
            setOnClickListener {
                playKeyFeedback(AudioManager.FX_KEYPRESS_RETURN)
                onEnter()
            }
        }
        tv.layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, weight).apply {
            setMargins(dp(2), dp(2), dp(2), dp(2))
        }
        return tv
    }

    // MARK: - 语音输入（sherpa-onnx 本地离线）

    private fun onMic() {
        if (micActive) {
            // 结束：停止识别、上屏并恢复字母键盘。
            micActive = false
            micGeneration += 1
            composeLabel.text = "正在识别…"
            val generation = micGeneration
            DurnAsrBackend.stop { result ->
                main.post {
                    if (generation != micGeneration) return@post
                    stopVoiceWave()
                    if (result.transcript.isNotEmpty()) {
                        micConnection?.commitText(result.transcript, 1)
                        composeLabel.text = "已上屏"
                    } else {
                        composeLabel.text = when (result.asrStatus) {
                            "noSpeech" -> "未识别到语音，请重试"
                            "onDeviceError" -> "识别失败，请重试"
                            else -> "未识别到语音"
                        }
                    }
                    micConnection = null
                    buildKeyboard()
                    candidateBar.removeAllViews()
                }
            }
            return
        }
        if (!DurnAsrBackend.hasMicPermission(this)) {
            composeLabel.text = "缺少麦克风权限：请先在启椟 App 中授予"
            return
        }
        micActive = true
        val generation = ++micGeneration
        micConnection = currentInputConnection
        composeLabel.text = "正在准备语音识别…"
        updateCandidateChrome()
        // 整个输入容器切换为语音输入状态。
        showVoicePanel()
        DurnAsrBackend.start(
            context = this,
            noteId = "ime_${System.currentTimeMillis()}",
            onState = { state, message, progress ->
                main.post {
                    if (micActive && generation == micGeneration) {
                        if (state == "recording") {
                            // 麦克风真正开始收音后才提示「正在听」并启动波纹，
                            // 避免模型加载阶段用户以为已在录音而丢前几秒语音。
                            composeLabel.text = "正在听…"
                            voiceTranscriptView?.text = "正在听，请说话…"
                            startVoiceWave()
                        } else {
                            composeLabel.text = when (state) {
                                "downloading" -> "下载语音模型 $progress% · $message"
                                "preparing" -> "正在加载本地模型…"
                                else -> message
                            }
                        }
                    }
                }
            },
            onPartial = { text ->
                main.post {
                    if (micActive && generation == micGeneration) {
                        composeLabel.text = "正在听…"
                        startVoiceWave()
                        updateVoiceTranscript(text)
                    }
                }
            },
            onStarted = { _, error ->
                main.post {
                    if (generation != micGeneration) {
                        // 用户在准备/下载阶段已结束本次语音：丢弃后台已启动的录音。
                        if (error == null) DurnAsrBackend.cancel(this)
                        return@post
                    }
                    if (error != null) {
                        micActive = false
                        stopVoiceWave()
                        composeLabel.text = error
                        micConnection = null
                        buildKeyboard()
                    }
                }
            },
        )
    }

    /** 语音输入面板：转写区 + 波纹动画 + 取消/结束操作，占据整个键盘容器。 */
    private fun showVoicePanel() {
        stopVoiceWave()
        keyboardHost.removeAllViews()
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), dp(10), dp(10), dp(6))
        }
        voiceTranscriptView = TextView(this).apply {
            textSize = 18f
            setTextColor(subText)
            gravity = Gravity.CENTER
            text = "正在准备语音识别…"
        }
        panel.addView(
            voiceTranscriptView,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f),
        )
        // 波纹：5 根竖条错峰脉动，表示正在收音。
        val wave = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        val bars = mutableListOf<View>()
        for (i in 0 until 5) {
            val bar = View(this).apply { setBackgroundColor(accent) }
            bars.add(bar)
            wave.addView(
                bar,
                LinearLayout.LayoutParams(dp(4), dp(26)).apply { setMargins(dp(4), 0, dp(4), 0) },
            )
        }
        voiceWaveBars = bars
        panel.addView(
            wave,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(40)),
        )
        val actions = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        actions.addView(keyView("✕ 取消", 1f, 16f) { onVoiceCancel() })
        actions.addView(keyView("结束并上屏", 1f, 16f) { onMic() })
        panel.addView(actions)
        keyboardHost.addView(
            panel,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(232)),
        )
    }

    private fun startVoiceWave() {
        stopVoiceWave()
        voiceWaveAnimators = voiceWaveBars.mapIndexed { i, bar ->
            ValueAnimator.ofFloat(0.25f, 1f).apply {
                duration = 480
                repeatCount = ValueAnimator.INFINITE
                repeatMode = ValueAnimator.REVERSE
                startDelay = (i * 90).toLong()
                addUpdateListener { bar.scaleY = it.animatedValue as Float }
                start()
            }
        }
    }

    private fun stopVoiceWave() {
        voiceWaveAnimators.forEach { it.cancel() }
        voiceWaveAnimators = emptyList()
    }

    private fun updateVoiceTranscript(text: String) {
        voiceTranscriptView?.let {
            it.text = text
            it.setTextColor(keyText)
        }
    }

    private fun onVoiceCancel() {
        micActive = false
        micGeneration += 1
        DurnAsrBackend.cancel(this)
        micConnection = null
        stopVoiceWave()
        buildKeyboard()
        composeLabel.text = ""
        candidateBar.removeAllViews()
    }

    override fun onDestroy() {
        prefsListener?.let { prefs.unregisterOnSharedPreferenceChangeListener(it) }
        prefsListener = null
        stopVoiceWave()
        candidateExecutor.shutdownNow()
        if (micActive) DurnAsrBackend.cancel(this)
        super.onDestroy()
    }

    /** 按压时轻微缩放，给出手指按下/抬起的即时视觉反馈（配合声音与触感）。 */
    private inner class KeyTextView(context: android.content.Context) : TextView(context) {
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN ->
                    animate().scaleX(0.95f).scaleY(0.95f).setDuration(55).start()
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                    animate().scaleX(1f).scaleY(1f).setDuration(55).start()
            }
            return super.onTouchEvent(event)
        }
    }

    private fun keyView(
        label: CharSequence,
        weight: Float,
        textSize: Float = 20f,
        isFunction: Boolean = false,
        sound: Int = AudioManager.FX_KEYPRESS_STANDARD,
        onTap: () -> Unit,
    ): TextView {
        val tv = KeyTextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(keyText)
            this.textSize = textSize
            isClickable = true
            isFocusable = false
            // 关闭系统默认点击音，改由 playKeyFeedback 按按键类型播放，避免叠音。
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            elevation = dp(1).toFloat()
            // Gboard 最佳实践：字母/数字用主色，功能键用灰色分层。
            background = RippleDrawable(
                ColorStateList.valueOf(Color.argb(60, 37, 99, 235)),
                rounded(if (isFunction) funcKeyBg else keyBg),
                null,
            )
            setOnClickListener {
                playKeyFeedback(sound)
                onTap()
            }
        }
        tv.layoutParams = LinearLayout.LayoutParams(0, dp(52), weight).apply {
            setMargins(dp(2), dp(2), dp(2), dp(2))
        }
        return tv
    }

    /** 删除键：功能键样式，长按连续删除。 */
    private fun backspaceKey(weight: Float): TextView {
        val tv = keyView("⌫", weight, 22f, isFunction = true, sound = AudioManager.FX_KEYPRESS_DELETE) {
            onBackspace()
        }
        val repeat = object : Runnable {
            override fun run() {
                onBackspace()
                main.postDelayed(this, 60)
            }
        }
        tv.setOnLongClickListener {
            main.postDelayed(repeat, 280)
            true
        }
        tv.setOnTouchListener { _, e ->
            if (e.action == MotionEvent.ACTION_UP || e.action == MotionEvent.ACTION_CANCEL) {
                main.removeCallbacks(repeat)
            }
            false
        }
        return tv
    }

    /** 按键反馈默认开启：按按键类型播放系统按键音 + 键盘触感。 */
    private fun playKeyFeedback(sound: Int = AudioManager.FX_KEYPRESS_STANDARD) {
        if (prefs.getBoolean("key_sound", true)) {
            audio?.playSoundEffect(sound)
        }
        if (prefs.getBoolean("key_haptic", true)) {
            rootView?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        }
    }

    private fun rounded(color: Int): GradientDrawable = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(7).toFloat()
    }

    // MARK: - 输入逻辑

    /** 把当前键入的拼音/数字实时写入输入框（composing 下划线），上屏时替换为中文。 */
    private fun syncComposing() {
        val ic = currentInputConnection ?: return
        // 空串同样写回，确保退格删掉最后一个拼音字母时不会把它提交成正文。
        ic.setComposingText(composing, 1)
        if (composing.isEmpty()) ic.finishComposingText()
    }

    private fun onLetter(ch: Char) {
        if (english) {
            currentInputConnection?.commitText(
                if (shiftOn) ch.uppercaseChar().toString() else ch.toString(),
                1,
            )
            // Shift：锁定则持续大写，否则单发后回小写。
            if (shiftOn && !shiftLocked) {
                shiftOn = false
                buildKeyboard()
                refreshCandidates()
            }
            return
        }
        composing.append(ch)
        syncComposing()
        refreshCandidates()
    }

    /** 数字 / 符号：直接上屏；若仍有未上屏拼音，先按原文上屏。 */
    private fun onSymbol(symbol: String) {
        if (composing.isNotEmpty()) commitRawComposing()
        currentInputConnection?.commitText(symbol, 1)
    }

    private fun onBackspace() {
        if (composing.isNotEmpty()) {
            composing.deleteCharAt(composing.length - 1)
            syncComposing()
            refreshCandidates()
        } else {
            sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
        }
    }

    private fun onSpace() {
        // 英文模式只上屏空格，绝不走候选/组合逻辑（避免空格多出中文候选）。
        if (english || composing.isEmpty()) {
            currentInputConnection?.commitText(" ", 1)
            return
        }
        val first = candidates.firstOrNull()
        if (first != null) {
            commitCandidate(first)
        } else {
            commitRawComposing()
        }
    }

    private fun onEnter() {
        if (!english && composing.isNotEmpty()) {
            val first = candidates.firstOrNull()
            if (first != null) commitCandidate(first) else commitRawComposing()
            return
        }
        if (!sendDefaultEditorAction(true)) {
            sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
        }
    }

    private fun commitRawComposing() {
        val raw = composing.toString()
        if (raw.isNotEmpty()) currentInputConnection?.commitText(raw, 1)
        composing.setLength(0)
        refreshCandidates()
    }

    private fun commitCandidate(candidate: ImeCandidate) {
        val query = composing.toString()
        val reading = candidate.reading
        currentInputConnection?.commitText(candidate.commitText, 1)
        ImeUsageStore.bump(this, candidate.commitText)
        ImeLexicon.learn(this, candidate.commitText)
        // 分段选词：候选只覆盖拼音前缀时，剩余拼音保留继续组词（株连 → bang → 帮）。
        val remain = if (
            query.isNotEmpty() && reading.isNotEmpty() &&
            reading.length < query.length && query.startsWith(reading)
        ) {
            query.substring(reading.length)
        } else {
            ""
        }
        composing.setLength(0)
        composing.append(remain)
        syncComposing()
        refreshCandidates()
    }

    private fun refreshCandidates() {
        val snapshot = composing.toString()
        if (english || snapshot.isEmpty()) {
            candidateGen += 1
            candidates = emptyList()
            renderCandidates()
            return
        }
        val gen = ++candidateGen
        val t9 = isT9Mode()
        val start = SystemClock.uptimeMillis()
        // 候选查询（native 引擎 + 语料注入 + 多级前缀回退）较重，移出输入线程避免逐键卡顿；
        // 结果按 generation 丢弃过期，快速连续输入只渲染最后一次（真机曾见首键 600ms 阻塞）。
        candidateExecutor.execute {
            val result = runCatching {
                if (t9) ImeLexicon.candidatesT9(this@DurnImeService, snapshot)
                else ImeLexicon.candidates(this@DurnImeService, snapshot)
            }.getOrDefault(emptyList())
            val elapsed = SystemClock.uptimeMillis() - start
            main.post {
                if (gen != candidateGen) return@post
                candidates = result
                lastRefreshMs = elapsed
                renderCandidates()
                Log.d(
                    "DurnIme",
                    "input=$snapshot candidates=${result.joinToString(",") { it.commitText }} ms=$elapsed",
                )
            }
        }
    }

    private fun renderCandidates() {
        candidateBar.removeAllViews()
        val query = composing.toString()
        val showPinyin = query.isNotEmpty() && !english && !numeric && !micActive
        if (showPinyin) {
            // 当前拼音以小字体固定在候选区首位，候选从其后开始展示。
            candidateBar.addView(
                TextView(this).apply {
                    text = query
                    textSize = 12f
                    setTextColor(subText)
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(8), 0, dp(2), 0)
                },
            )
        }
        when {
            query.isEmpty() -> {
                // 启动提示仅演示 3 秒，之后候选区留空；语音转写期间由 showTranscript 接管。
                if (introVisible && !english && !numeric && !micActive) {
                    candidateBar.addView(hint("启椟拼音 · 输入拼音后点击候选上屏"))
                }
            }
            candidates.isEmpty() -> candidateBar.addView(
                hint(
                    if (!ImeLexicon.isReady && !isT9Mode()) "词典加载中…"
                    else "无匹配，空格上屏原文",
                ),
            )
            else -> candidates.forEach { candidate ->
                val tv = TextView(this).apply {
                    text = candidate.text
                    textSize = 17f
                    setTextColor(if (candidate.isPhrase) accent else keyText)
                    gravity = Gravity.CENTER
                    setPadding(dp(10), dp(8), dp(10), dp(8))
                    isClickable = true
                    setOnClickListener { commitCandidate(candidate) }
                }
                candidateBar.addView(tv)
            }
        }
        // 右侧只显示键盘状态（拼音已在候选区首位），语音状态仍由 composeLabel 承担。
        updateCandidateChrome()
        main.post { updateMoreKey() }
    }

    private fun hint(text: String): TextView = TextView(this).apply {
        this.text = text
        textSize = 13f
        setTextColor(subText)
        setPadding(dp(10), 0, dp(10), 0)
        gravity = Gravity.CENTER_VERTICAL
    }

    /** 语音输入时，候选区作为连续转写区展示识别文本。 */
    private fun showTranscript(text: String) {
        candidateBar.removeAllViews()
        candidateBar.addView(
            TextView(this).apply {
                this.text = text
                textSize = 17f
                setTextColor(keyText)
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12), 0, dp(12), 0)
            },
        )
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
