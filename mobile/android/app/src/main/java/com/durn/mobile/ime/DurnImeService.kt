package com.durn.mobile.ime

import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.text.SpannableString
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.view.MotionEvent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.StateListDrawable
import android.inputmethodservice.InputMethodService
import android.media.AudioManager
import android.net.Uri
import android.os.Handler
import android.os.Build
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.TextView
import com.durn.mobile.BuildConfig
import com.durn.mobile.R
import com.durn.mobile.asr.DurnAsrBackend
import com.durn.mobile.sync.DurnSyncHost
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
    // 候选行控件：品牌图标固定在候选行最左（点击进入键盘设置），候选行其余位置只放拼音与候选。
    private lateinit var brandIcon: ImageView
    private lateinit var candidateScroll: HorizontalScrollView
    private lateinit var moreKey: TextView
    /** 候选行容器：英文 / 数字符号态整行隐藏，中文态加品牌色激活描边。 */
    private var candidateRowView: LinearLayout? = null

    private val composing = StringBuilder()
    private val main = Handler(Looper.getMainLooper())
    private var rootView: View? = null
    /**
     * 键盘三态（互斥）：中文 / 英文 / 数字符号。
     * 同一时刻只有一种状态，切换即替换主键区，不再用两个布尔位拼出「既英文又数字」。
     */
    private var state = ImeState.CHINESE
    /** 进入符号页之前的字母态，供「ABC / 完成」原路返回。 */
    private var lastLetterState = ImeState.CHINESE
    /** 数字符号页第 2 页（#+= 更多符号）。 */
    private var symbolPage = 0
    /** 中文 / 英文快捷判断：三态派生的只读视图，避免各处再拼布尔条件。 */
    private val english: Boolean get() = state.isEnglish
    private val numeric: Boolean get() = state.isSymbol
    private var split = false
    private var shiftOn = false
    private var shiftLocked = false
    private var lastShiftTap = 0L
    // 折叠外屏（窄屏）中文默认九宫格；可一键切换 26 键。大屏始终 26 键分栏。
    private var t9 = true
    private var candidates: List<ImeCandidate> = emptyList()
    /** 当前候选列表对应的输入串；用于上屏前判断候选是否已过期（防止把旧前缀候选顶掉整串输入）。 */
    private var candidatesFor: String = ""
    /** 当前候选是否全部是辅助候选（近键纠错 / 简称展开）：只能点击，不占默认首位、不抢空格。 */
    private var candidatesAuxiliary = false
    private var lastRefreshMs = 0L

    /** 符号键长按弹出的副符号条（同一时刻只允许一个）。 */
    private var altPopup: PopupWindow? = null

    /** 候选查询后台串行执行：native 查询 / 语料注入 / 前缀回退都不在输入线程做。 */
    private val candidateExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-ime-candidates").apply { isDaemon = true }
    }

    /** 候选请求代号：仅渲染与最新一次请求匹配的结果，快速输入时丢弃过期结果。 */
    private var candidateGen = 0
    /** 选词频次落盘（SharedPreferences）放后台，避免上屏瞬间在输入线程做 IO。 */
    private val feedbackExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-ime-feedback").apply { isDaemon = true }
    }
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

    // 语义色只从 DurnColors 读取，键盘内不再出现原始色值。
    // 深色不是把浅色反转：accent 取提亮变体，键帽 #232A38 上仍有 13.5:1。
    private val colors: DurnColors.Palette get() = DurnColors.forNight(dark)
    private val bg: Int get() = colors.window
    private val keyBg: Int get() = colors.key
    private val keyText: Int get() = colors.text
    private val subText: Int get() = colors.textSecondary
    private val accent: Int get() = colors.brand

    /**
     * 中文输入态 = 三态里的中文态（字母页 / 九宫格页）。
     *
     * 数字符号页不是「中文输入」：中 / 英键与回车键在符号页不亮品牌色，
     * 用户一眼就能看出当前是拼音态还是符号态。
     */
    private val chineseInputActive: Boolean get() = state == ImeState.CHINESE

    /**
     * 外观三态：跟随系统 / 浅色 / 深色。
     * 与 App 的「外观」设置共用同一份偏好（`durn_ime` / `appearance_mode`），
     * 键盘与 App 不会出现一个浅色一个深色；未设置时按系统夜间模式。
     */
    private fun resolveNightMode(): Boolean = when (prefs.getString("appearance_mode", "system")) {
        "light" -> false
        "dark" -> true
        else -> (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
    }


    /**
     * 全角标点只在「中文模式 + 用户主动开启中文标点」时生效；出厂默认半角。
     * 与桌面 0.1.36 的 punctuationWidth=.halfWidth 对齐：进入中文态不等于要全角，
     * 英文、数字、字面串始终半角。
     */
    private val fullWidthPunctuation: Boolean
        get() = PunctuationMap.fullWidth(english, prefs.getBoolean("chinese_punctuation", false))

    /** 近键纠错总开关（设置「策略」页），出厂开启。关闭后不进近键召回。 */
    private val nearKeyEnabled: Boolean get() = prefs.getBoolean("near_key_correction", true)

    /**
     * 主动纠错：非法整串且近键有整串命中时，纠错词占默认首位、由空格 / 回车直接上屏。
     * 关闭后近键仍出候选，但只能点击，空格保持原文。
     */
    private val proactiveCorrection: Boolean get() = prefs.getBoolean("proactive_correction", true)

    /** 应用三态切换：进入符号页前记住字母语种，保证 ABC / 完成 原路返回。 */
    private fun applyState(next: ImeState) {
        lastLetterState = ImeModeSwitch.rememberLetterState(state, lastLetterState)
        state = next
        if (next != ImeState.SYMBOL) symbolPage = 0
    }

    // 尺寸随屏幕形态自适应：横屏时压缩行高与候选行，避免键盘占掉大半个屏幕。
    private var keyHeightPx = 0
    private var candidateHeightPx = 0

    override fun onCreate() {
        super.onCreate()
        // 输入法服务是常驻的，且作为默认输入法拥有剪贴板读取豁免：
        // 用户开启过同步时由它托管，页面被回收 / 进程重建后仍能保持广播与剪贴板监听。
        DurnSyncHost.startIfEnabled(this)
        // 中英模式跨进程保留：重进应用/输入法被回收后不无故退回中文。
        state = if (prefs.getBoolean("input_english", false)) ImeState.ENGLISH else ImeState.CHINESE
        lastLetterState = state
        // 「中文标点」开关在键盘展开时改动也要立刻生效，不能等下次弹键盘。
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            when (key) {
                "chinese_punctuation", "near_key_correction", "proactive_correction" ->
                    if (::keyboardHost.isInitialized && !micActive) {
                        main.post {
                            buildKeyboard()
                            refreshCandidates()
                        }
                    }
                // 外观三态在任何页面切换后立刻生效：键盘颜色是构建期写进 View 的，
                // 必须整体重建输入视图，不能只重绘某一块。
                "appearance_mode" -> if (::keyboardHost.isInitialized) {
                    main.post {
                        dark = resolveNightMode()
                        setInputView(onCreateInputView())
                    }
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
        dark = resolveNightMode()
        measureKeyboardLayout()
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
            setPadding(dp(4), dp(6), dp(4), dp(8))
            isHapticFeedbackEnabled = true
            isSoundEffectsEnabled = true
        }
        // 键盘窗口会铺到手势条/导航栏区域下：底部补 inset，避免空格/回车被手势条压住，
        // 也避免拇指在系统手势区起手被系统抢走（主流输入法都留这段安全区）。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            root.setOnApplyWindowInsetsListener { v, insets ->
                val bottom = insets.getInsets(WindowInsets.Type.navigationBars()).bottom
                v.setPadding(dp(4), dp(6), dp(4), dp(8) + bottom)
                insets
            }
        } else {
            @Suppress("DEPRECATION")
            root.setOnApplyWindowInsetsListener { v, insets ->
                v.setPadding(dp(4), dp(6), dp(4), dp(8) + insets.systemWindowInsetBottom)
                insets
            }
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
            contentDescription = "启椟 Durn / 键盘设置"
            isClickable = true
            isFocusable = false
            setOnClickListener { openSettings() }
        }
        candidateRow.addView(
            brandIcon,
            LinearLayout.LayoutParams(dp(34), LinearLayout.LayoutParams.MATCH_PARENT),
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
        candidateRowView = candidateRow
        root.addView(
            candidateRow,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, candidateHeightPx),
        )

        keyboardHost = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(
            keyboardHost,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT),
        )
        // 单手右手拇指：整列按屏宽比例左移（竖屏/横屏/宽屏取不同比例）。
        applyKeyboardSideBias()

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
        // restarting=true 表示同一个输入框被系统重启（如窗口焦点短暂变化），
        // 此时清空组合串会把用户打到一半的拼音丢掉，表现为「输入突然断了」。
        if (!restarting) {
            composing.setLength(0)
            candidates = emptyList()
            candidatesFor = ""
        } else {
            syncComposing()
        }
        if (::candidateBar.isInitialized) refreshCandidates()
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        // onStartInputView 每次弹键盘必调；预热放这里（onCreateInputView 在视图复用时可能不触发）。
        DurnAsrBackend.warmUp(this)
        ImeLexicon.warmUp(this)
        // 仅切换目标输入框（非 restart）时清空未上屏拼音，避免把旧组合带到新输入框。
        if (!restarting) {
            composing.setLength(0)
            candidates = emptyList()
            candidatesFor = ""
        }
        if (::candidateBar.isInitialized) showIntroBriefly()
    }

    /** 关闭全屏提取模式：横屏时不把输入框抽到全屏，键盘与内容同屏更接近主流输入法。 */
    override fun onEvaluateFullscreenMode(): Boolean = false

    override fun onFinishInput() {
        super.onFinishInput()
        altPopup?.dismiss()
        // 切换输入框/收起键盘时结束组合态，避免旧拼音残留在上一個输入框里。
        currentInputConnection?.finishComposingText()
        composing.setLength(0)
        candidates = emptyList()
        candidatesFor = ""
    }

    // MARK: - 键盘布局

    private fun buildKeyboard() {
        altPopup?.dismiss()
        keyboardHost.removeAllViews()
        split = shouldSplit()
        if (state.isSymbol) {
            // 数字符号态：整块字母区被数字/符号页替换，底行是 ABC / #+= / 空格 / Del / 完成 / 语音。
            buildSymbolLayout()
            keyboardHost.addView(symbolBottomRow())
        } else {
            when {
                split -> buildSplitLayout()
                isT9Mode() -> buildT9Layout()
                else -> buildFullLayout()
            }
            keyboardHost.addView(quickRow())
            keyboardHost.addView(bottomRow())
        }
        updateCandidateChrome()
        logKeyboardGeometry()
    }

    /**
     * 单手可达性：把整列键盘按屏宽比例向左偏移。
     * 左侧仍保留基础 4dp（不会被挤到屏幕边缘），右侧多出的留白是
     * 「右缘键进入右拇指舒适弧」的代价；比例与依据见 KeyboardGeometry.sideInsets。
     */
    private fun applyKeyboardSideBias() {
        val cfg = resources.configuration
        val landscape = cfg.orientation == Configuration.ORIENTATION_LANDSCAPE ||
            cfg.screenHeightDp < cfg.screenWidthDp
        val form = KeyboardGeometry.formFor(cfg.screenWidthDp, cfg.smallestScreenWidthDp, landscape)
        val (left, right) = KeyboardGeometry.sidePaddingPx(resources.displayMetrics.widthPixels, form)
        keyboardHost.setPadding(left, 0, right, 0)
    }

    /**
     * 调试测量：把每个键的命中区（整格）与视觉区（背景 2dp 内缩）位置写到 logcat，
     * 供真机 / 模拟器与 KeyboardGeometry 的计算值逐键对照：
     *   adb logcat -s DurnImeLayout
     * 只在 debug 构建输出，不影响发布包。
     */
    private fun logKeyboardGeometry() {
        if (!BuildConfig.DEBUG) return
        keyboardHost.post {
            val cfg = resources.configuration
            val landscape = cfg.orientation == Configuration.ORIENTATION_LANDSCAPE ||
                cfg.screenHeightDp < cfg.screenWidthDp
            val form = KeyboardGeometry.formFor(cfg.screenWidthDp, cfg.smallestScreenWidthDp, landscape)
            val insets = KeyboardGeometry.sideInsets(form)
            Log.i(
                "DurnImeLayout",
                "form=$form screen=${cfg.screenWidthDp}dp host=${keyboardHost.width}px " +
                    "pad=${keyboardHost.paddingLeft}/${keyboardHost.paddingRight}px " +
                    "netShift=${insets.netShiftRatio * cfg.screenWidthDp}dp",
            )
            val hostLocation = IntArray(2).also { keyboardHost.getLocationOnScreen(it) }
            val report = StringBuilder()
            collectKeyRects(keyboardHost, hostLocation, report)
            report.toString().chunked(3000).forEach { Log.i("DurnImeLayout", it) }
        }
    }

    /** 递归收集可点击键：命中区 [left,right]，视觉中心与命中中心必须重合。 */
    private fun collectKeyRects(parent: View, hostLocation: IntArray, report: StringBuilder) {
        val group = parent as? ViewGroup ?: return
        for (index in 0 until group.childCount) {
            val child = group.getChildAt(index)
            if (child is ViewGroup) {
                collectKeyRects(child, hostLocation, report)
                continue
            }
            val label = (child as? TextView)?.text?.toString()
            if (!child.isClickable || label.isNullOrBlank()) continue
            val location = IntArray(2).also { child.getLocationOnScreen(it) }
            val left = location[0] - hostLocation[0]
            val right = left + child.width
            val hitCenter = (left + right) / 2f
            // 背景 InsetDrawable 四边各缩 2dp：视觉区中心与命中中心相同（只缩边、不偏移）。
            val visualCenter = ((left + dp(2)) + (right - dp(2))) / 2f
            report.append("$label hit=[$left,$right] hitC=$hitCenter visualC=$visualCenter\n")
        }
    }

    /** 九宫格仅在窄屏（折叠外屏 / 手机竖屏）中文非数字模式生效。 */
    private fun t9Available(): Boolean =
        !split && !english && !numeric &&
            resources.configuration.screenWidthDp < 480

    private fun isT9Mode(): Boolean = t9Available() && t9

    /**
     * 只有「最小宽度 ≥ 600dp」的大屏（平板 / 折叠屏展开内屏）才左右分栏。
     *
     * 不能用当前宽度判断：普通手机横屏时宽度也会 ≥ 600dp，但用户预期仍是一整块
     * 26 键（Gboard / iOS / 搜狗在手机横屏都不分栏）。误分栏会让键位整体位移，
     * 是「键位和其他输入法不一样、经常按错」的主要原因之一。
     */
    private fun shouldSplit(): Boolean =
        resources.configuration.smallestScreenWidthDp >= 600

    /**
     * 尺寸自适应：
     *  - 竖屏：候选行 46dp、字母行 52dp（与主流一致，键高 ≥ 48dp 触控基线）；
     *  - 横屏：候选行 38dp、字母行 40dp，整键盘约屏高 50%，不再占掉大半屏。
     */
    private fun measureKeyboardLayout() {
        val cfg = resources.configuration
        val landscape = cfg.orientation == Configuration.ORIENTATION_LANDSCAPE ||
            cfg.screenHeightDp < cfg.screenWidthDp
        val candidateDp = if (landscape) 38 else 46
        candidateHeightPx = dp(candidateDp)
        val targetHeightDp = minOf(280, (cfg.screenHeightDp * 0.46f).toInt())
        val paddingDp = if (landscape) 6 else 14
        val rowDp = ((targetHeightDp - candidateDp - paddingDp) / 4f)
            .coerceIn(if (landscape) 40f else 46f, 52f)
            .toInt()
        keyHeightPx = dp(rowDp)
    }

    private fun buildFullLayout() {
        val row1 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in "qwertyuiop") row1.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        // 删除键固定在键盘右上角；比字母键宽（主流 1.3–1.5 格），降低误触转发概率。
        row1.addView(backspaceKey(KeyboardGeometry.FULL_BACKSPACE))
        keyboardHost.addView(row1)
        // 物理键盘错位：asdfghjkl 右移半格，zxcvbnm 再右移半格（Z 落 A、S 中间）。
        // 二、三行右侧是与退格同列的回车列（回车跨两行），与 Del 完全分离、互不重叠。
        keyboardHost.addView(
            rowsWithEnterColumn(
                listOf(
                    letterRow("asdfghjkl", KeyboardGeometry.FULL_R2_LEAD, KeyboardGeometry.FULL_R2_TRAIL),
                    thirdLetterRowFull(),
                ),
                KeyboardGeometry.FULL_MAIN,
                KeyboardGeometry.FULL_ENTER,
            ),
        )
    }

    /**
     * 数字符号态主键区：0-9 / @#$%&*-+() / 中文常用标点；
     * 第 2 页（#+=）保留既有符号口径：`# < > | [ ] { } ~ $` 与相邻的 `+ - * / =`。
     */
    private fun buildSymbolLayout() {
        val rows = if (symbolPage == 0) {
            listOf(
                "1234567890",
                "@#\$%&*-+()",
                "，。？！：；“”、…",
            )
        } else {
            listOf(
                "#<>|[]{}~\$",
                "+-*/=_^\\°",
                "¥£€¢©®™§·",
            )
        }
        if (!split) {
            rows.forEach { keyboardHost.addView(charRow(it)) }
            return
        }
        // 分栏：每行 5+5，中间留安全间隙；与字母页同一左右分体结构。
        val container = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val left = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val right = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        rows.forEach { line ->
            left.addView(charRow(line.take(5)))
            right.addView(charRow(line.drop(5)))
        }
        container.addView(left, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        container.addView(View(this), LinearLayout.LayoutParams(dp(28), 1))
        container.addView(right, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        keyboardHost.addView(container)
    }

    /** 整幅第三行：总权重 FULL_TOTAL，左移一格起（Z 落 A、S 中间），7 字母等宽。 */
    private fun thirdLetterRowFull(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        // Shift / 空白只占左侧一格错位空白，z 从第二格起（与标准键盘一致）。
        // 中文态这里不再放「品牌/设置」入口：主流该位置是 Shift，误触进入设置会打断输入。
        if (english) {
            row.addView(shiftKey(KeyboardGeometry.FULL_R3_LEAD))
        } else {
            row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, KeyboardGeometry.FULL_R3_LEAD))
        }
        for (ch in "zxcvbnm") row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, KeyboardGeometry.FULL_R3_TRAIL))
        return row
    }

    /** 折叠外屏九宫格（T9）布局：3 列数字 + 右侧功能列。 */
    private fun buildT9Layout() {
        keyboardHost.addView(
            t9Row(
                listOf(
                    t9KeyView("符", "") { applyState(ImeState.SYMBOL); buildKeyboard(); refreshCandidates() },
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
                    keyView("↵", 1f, 20f, chineseActive = true, sound = AudioManager.FX_KEYPRESS_RETURN) { onEnter() },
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
            // 中文态该位置保持空白错位，不再放会跳转设置页的品牌入口。
            row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, KeyboardGeometry.SPLIT_L3_LEAD))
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
        lastRow.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, KeyboardGeometry.SPLIT_RL3_LEAD))
        for (ch in "nm") lastRow.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        val comma = PunctuationMap.comma(fullWidthPunctuation)
        lastRow.addView(keyView(comma, 1f) { onSymbol(comma) })
        // 标点键：与底行「123」同效，切换到数字符号键盘面。
        lastRow.addView(
            keyView("标点", 1f, 14f, isFunction = true) {
                applyState(ImeState.SYMBOL)
                buildKeyboard()
                refreshCandidates()
            },
        )
        lastRow.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, KeyboardGeometry.SPLIT_RL3_TRAIL))
        lowerRows.addView(lastRow)
        val lower = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        lower.addView(
            lowerRows,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, KeyboardGeometry.SPLIT_LOWER_TOTAL),
        )
        lower.addView(enterKey(KeyboardGeometry.ENTER_WEIGHT, stretch = true))
        right.addView(lower)
        container.addView(left, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        // 中缝安全间隙：Z Fold 展开态双手握持时，两侧拇指区之间留出不会被误触的空白。
        container.addView(View(this), LinearLayout.LayoutParams(dp(28), 1))
        container.addView(right, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        keyboardHost.addView(container)
    }

    /**
     * 候选行显隐与激活描边：
     *  - 只有中文态显示候选栏（英文直出、数字符号页都不显示）；
     *  - 中文态给候选栏一层品牌色描边，表示「候选区已激活」；
     *  - 语音态由语音状态文本接管，隐藏品牌入口与翻页引导。
     */
    private fun updateCandidateChrome() {
        val show = state.showsCandidates && !micActive
        candidateRowView?.visibility = if (show) View.VISIBLE else View.GONE
        candidateRowView?.background = if (show) candidateBarBorder() else null
        brandIcon.visibility = if (micActive) View.GONE else View.VISIBLE
        composeLabel.visibility = if (micActive) View.VISIBLE else View.GONE
        moreKey.visibility = if (micActive) View.GONE else View.VISIBLE
        updateMoreKey()
    }

    /** 候选栏激活描边：品牌色 1dp 圆角框，只在中文态出现。 */
    private fun candidateBarBorder(): Drawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(8).toFloat()
        setColor(Color.TRANSPARENT)
        setStroke(dp(1), accent)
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
            row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, leftSpacer))
        }
        for (ch in letters) {
            row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        }
        if (rightSpacer > 0f) {
            row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, rightSpacer))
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
        if (rightPad > 0f) row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, rightPad))
        return row
    }

    /** 符号行；rightPad 为右侧补白权重，用于把该行补齐到统一总权重（等宽）。 */
    private fun charRow(symbols: String, rightPad: Float = 0f): LinearLayout {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in symbols) {
            val key = keyView(ch.toString(), 1f, 18f) { onSymbol(ch.toString()) }
            attachAlternates(key, ch.toString())
            row.addView(key)
        }
        if (rightPad > 0f) row.addView(View(this), LinearLayout.LayoutParams(0, keyHeightPx, rightPad))
        return row
    }

    /**
     * 符号键长按：在键上方弹出同键的次高频符号（`_ ~ \ ^ [ ] { } < >` 等）。
     *
     * 常驻符号页只有 20 个格位，装不下全部常用符号；主流输入法用「同键长按」
     * 承载这一档，既不新增页面层级，也不改变键宽与命中区。
     */
    private fun attachAlternates(key: TextView, symbol: String) {
        val options = PunctuationMap.longPressOptions(symbol)
        if (options.isEmpty()) return
        key.setOnLongClickListener {
            playKeyFeedback(sound = AudioManager.FX_KEYPRESS_STANDARD)
            showAlternates(key, options)
            true
        }
    }

    private fun showAlternates(anchor: View, options: List<String>) {
        altPopup?.dismiss()
        val cell = dp(46)
        val pad = dp(5)
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(pad, pad, pad, pad)
            // 整条弹层用不透明底色（与键同色）：避免半透明缝隙里透出被遮住的按键，
            // 看起来像「弹层里多了个奇怪符号」。
            background = rounded(keyBg)
        }
        for (symbol in options) {
            val tv = TextView(this).apply {
                text = symbol
                textSize = 22f
                gravity = Gravity.CENTER
                setTextColor(keyText)
                isClickable = true
                isFocusable = false
                background = keyBackground(keyBg, colors.keyPressed)
                contentDescription = symbol
                setOnClickListener {
                    playKeyFeedback()
                    altPopup?.dismiss()
                    onSymbol(symbol)
                }
            }
            row.addView(tv, LinearLayout.LayoutParams(cell, cell))
        }
        val width = cell * options.size + pad * 2
        val height = cell + pad * 2
        val popup = PopupWindow(row, width, height, false).apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            isOutsideTouchable = true
            elevation = dp(6).toFloat()
        }
        altPopup = popup
        // 只向上弹：键盘在下半屏，上方永远有空间，也不会盖住输入框光标所在行。
        popup.showAsDropDown(anchor, anchor.width / 2 - width / 2, -(height + anchor.height + dp(4)))
    }

    /**
     * 字母态快捷行：左右各 4 个常用标点 + 「快捷 / 表情」入口。
     *
     * 中文态优先中文标点（，。？！：；、…），英文态优先英文标点（? ! : ; , . " '）；
     * 这一行不改变主键区，只把高频标点从符号页搬到拇指可达的位置。
     */
    private fun quickRow(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val left = if (english) listOf("?", "!", ":", ";") else listOf("，", "。", "？", "！")
        val right = if (english) listOf(",", ".", "\"", "'") else listOf("：", "；", "、", "…")
        val height = (keyHeightPx * 0.84f).toInt()
        left.forEach { symbol ->
            row.addView(quickKey(symbol, height) { onSymbol(symbol) })
        }
        // 功能入口比标点略宽：窄屏（九宫格外屏）也能放下两个汉字，不竖排折行。
        row.addView(quickKey("快捷", height, isFunction = true, weight = 1.35f) { showQuickSymbols(it) })
        // 中间留白：左右两组标点分居两侧，中间不放大拇指容易误触的键。
        row.addView(View(this), LinearLayout.LayoutParams(0, height, 0.9f))
        right.forEach { symbol ->
            row.addView(quickKey(symbol, height) { onSymbol(symbol) })
        }
        row.addView(quickKey("表情", height, isFunction = true, weight = 1.35f) { showEmoji(it) })
        return row
    }

    private fun quickKey(
        label: String,
        height: Int,
        isFunction: Boolean = false,
        weight: Float = 1f,
        onTap: (View) -> Unit,
    ): TextView {
        val state = DurnColors.keyColors(colors, function = isFunction, chineseActive = false)
        return KeyTextView(this).apply {
            text = label
            textSize = 13f
            isSingleLine = true
            includeFontPadding = false
            gravity = Gravity.CENTER
            setTextColor(state.glyph)
            isClickable = true
            isFocusable = false
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            background = keyBackground(state.fill, state.pressed)
            contentDescription = label
            setOnClickListener { view ->
                playKeyFeedback()
                onTap(view)
            }
            layoutParams = LinearLayout.LayoutParams(0, height, weight).apply {
                setMargins(dp(2), dp(2), dp(2), dp(2))
            }
        }
    }

    /** 字母态底行：语言键 / 123 / 空格 / 语音 / 粘贴 / 撤销。 */
    private fun bottomRow(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val t9Mode = isT9Mode()
        val modeWeight = if (t9Mode) KeyboardGeometry.T9_UNIT else KeyboardGeometry.BOTTOM_MODE
        modeKey = keyView(
            state.languageLabel,
            modeWeight,
            15f,
            isFunction = false,
            chineseActive = chineseInputActive,
        ) {
            // 切模式前先把未上屏拼音原样落字；否则旧组合会留在输入框里，
            // 首次空格/英文输入会把它顶掉或拼进英文，表现为「切了模式还带着中文状态」。
            if (composing.isNotEmpty()) {
                commitRawComposing()
            } else {
                currentInputConnection?.finishComposingText()
            }
            val next = ImeModeSwitch.toggleLanguage(state)
            applyState(next)
            prefs.edit().putBoolean("input_english", next.isEnglish).apply()
            shiftOn = false
            shiftLocked = false
            composing.setLength(0)
            candidates = emptyList()
            candidatesFor = ""
            buildKeyboard()
            refreshCandidates()
        }
        // 键帽文字只说明语言，读屏补上「点了会怎样」，避免「中」被读成无动作的符号。
        modeKey.contentDescription = if (english) "切换到中文输入" else "切换到英文输入"
        row.addView(modeKey)
        if (t9Mode) {
            // 九宫格：空格 / 回车已在网格内，底行只放布局切换、符号页与快捷入口。
            row.addView(
                keyView(if (t9) "26键" else "9键", KeyboardGeometry.T9_UNIT, 11f, isFunction = true) {
                    t9 = !t9
                    composing.setLength(0)
                    candidates = emptyList()
                    candidatesFor = ""
                    buildKeyboard()
                    refreshCandidates()
                },
            )
            layoutKey = keyView("123", KeyboardGeometry.T9_UNIT, 14f, isFunction = true) {
                applyState(ImeModeSwitch.enterSymbol(state))
                buildKeyboard()
                refreshCandidates()
            }
            row.addView(layoutKey)
            row.addView(keyView("粘贴", KeyboardGeometry.T9_UNIT, 12f, isFunction = true) { pasteClipboard() })
            row.addView(keyView("撤销", KeyboardGeometry.T9_UNIT, 12f, isFunction = true) { undoLast() })
            micKey = micButton(KeyboardGeometry.T9_UNIT)
            row.addView(micKey)
            return row
        }
        // 窄屏中文：底行提供「9键 / 26键」切换（横屏/宽屏不出现，避免无效键）。
        if (t9Available()) {
            row.addView(
                keyView(if (t9) "26键" else "9键", KeyboardGeometry.BOTTOM_T9, 13f, isFunction = true) {
                    t9 = !t9
                    composing.setLength(0)
                    candidates = emptyList()
                    candidatesFor = ""
                    buildKeyboard()
                    refreshCandidates()
                },
            )
        }
        layoutKey = keyView("123", KeyboardGeometry.BOTTOM_LAYOUT, 15f, isFunction = true) {
            applyState(ImeModeSwitch.enterSymbol(state))
            buildKeyboard()
            refreshCandidates()
        }
        row.addView(layoutKey)
        // 空格弹性填充到与字母行等宽：主流输入法里空格是整行最宽的键（约 40–50% 屏宽）。
        // 回车统一在右侧二、三行（与字母页同列），底行不再重复放，权重给空格。
        val spaceWeight = KeyboardGeometry.bottomSpaceWeight(hasT9Toggle = t9Available())
        row.addView(
            keyView("空格", spaceWeight, 15f, sound = AudioManager.FX_KEYPRESS_SPACEBAR) { onSpace() },
        )
        micKey = micButton(KeyboardGeometry.BOTTOM_MIC)
        row.addView(micKey)
        row.addView(keyView("粘贴", KeyboardGeometry.BOTTOM_PASTE, 14f, isFunction = true) { pasteClipboard() })
        row.addView(keyView("撤销", KeyboardGeometry.BOTTOM_UNDO, 14f, isFunction = true) { undoLast() })
        return row
    }

    /** 数字符号态底行：ABC（返回）/ #+=（更多符号）/ 空格 / Del / 完成 / 语音。 */
    private fun symbolBottomRow(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        row.addView(
            keyView("ABC", KeyboardGeometry.BOTTOM_MODE, 15f, isFunction = true) {
                applyState(ImeModeSwitch.backToLetters(lastLetterState))
                buildKeyboard()
                refreshCandidates()
            },
        )
        row.addView(
            keyView("#+=", KeyboardGeometry.BOTTOM_MORE, 14f, isFunction = true) {
                symbolPage = if (symbolPage == 0) 1 else 0
                buildKeyboard()
            },
        )
        row.addView(
            keyView("空格", KeyboardGeometry.SYMBOL_SPACE, 15f, sound = AudioManager.FX_KEYPRESS_SPACEBAR) {
                currentInputConnection?.commitText(" ", 1)
            },
        )
        row.addView(
            keyView("Del", KeyboardGeometry.BOTTOM_DEL, 15f, isFunction = true) { onBackspace() },
        )
        row.addView(
            keyView("完成", KeyboardGeometry.BOTTOM_DONE, 15f, isFunction = false, chineseActive = false) {
                applyState(ImeModeSwitch.backToLetters(lastLetterState))
                buildKeyboard()
                refreshCandidates()
            },
        )
        micKey = micButton(KeyboardGeometry.BOTTOM_MIC)
        row.addView(micKey)
        return row
    }

    /** 语音键：麦克风图标 + 「语音」文案，图标跟随键帽前景色。 */
    private fun micButton(weight: Float): TextView {
        val state = DurnColors.keyColors(colors, function = true, chineseActive = false)
        return KeyTextView(this).apply {
            text = "语音"
            // 九宫格底行只有 1/6 屏宽，图标放上方、文字缩小，避免「语音」竖排折行。
            val compact = isT9Mode()
            textSize = if (compact) 11f else 13f
            isSingleLine = true
            includeFontPadding = false
            gravity = Gravity.CENTER
            setTextColor(state.glyph)
            if (compact) {
                setCompoundDrawablesWithIntrinsicBounds(0, R.drawable.ic_mic, 0, 0)
            } else {
                setCompoundDrawablesWithIntrinsicBounds(R.drawable.ic_mic, 0, 0, 0)
            }
            compoundDrawablePadding = dp(2)
            compoundDrawableTintList = android.content.res.ColorStateList.valueOf(state.glyph)
            isClickable = true
            isFocusable = false
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            background = keyBackground(state.fill, state.pressed)
            contentDescription = "语音输入"
            setOnClickListener { playKeyFeedback(); onMic() }
            layoutParams = LinearLayout.LayoutParams(0, keyHeightPx, weight)
        }
    }

    /** 快捷入口：常用成对符号 / 全角标点，点选即整串上屏（不含表情与业务数据）。 */
    private fun showQuickSymbols(anchor: View) {
        val symbols = listOf(
            "「」", "『』", "（）", "《》", "【】", "“”",
            "——", "……", "·", "￥", "℃", "‰",
        )
        showInsertPopup(anchor, symbols, cellWidth = dp(56))
    }

    /** 表情入口：常用表情直接上屏，不做云联想、不记录使用历史。 */
    private fun showEmoji(anchor: View) {
        val emoji = listOf(
            "😀", "😂", "😅", "🙏", "👍", "🎉",
            "❤️", "😭", "😡", "🤔", "😴", "👌",
            "😍", "🤝", "💪", "🔥", "✨", "✅",
        )
        showInsertPopup(anchor, emoji, cellWidth = dp(46), columns = 6)
    }

    /** 通用「点选即上屏」弹层（快捷符号 / 表情共用）。 */
    private fun showInsertPopup(
        anchor: View,
        items: List<String>,
        cellWidth: Int,
        columns: Int = 6,
    ) {
        altPopup?.dismiss()
        val pad = dp(6)
        val cellHeight = dp(44)
        val grid = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            background = rounded(keyBg)
        }
        items.chunked(columns).forEach { line ->
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            line.forEach { item ->
                row.addView(
                    TextView(this).apply {
                        text = item
                        textSize = if (item.length > 2) 16f else 20f
                        gravity = Gravity.CENTER
                        setTextColor(keyText)
                        isClickable = true
                        isFocusable = false
                        background = keyBackground(keyBg, colors.keyPressed)
                        contentDescription = item
                        setOnClickListener {
                            playKeyFeedback()
                            altPopup?.dismiss()
                            insertQuickText(item)
                        }
                    },
                    LinearLayout.LayoutParams(cellWidth, cellHeight),
                )
            }
            grid.addView(row)
        }
        val width = cellWidth * columns + pad * 2 + dp(10)
        val height = cellHeight * ((items.size + columns - 1) / columns) + pad * 2
        val popup = PopupWindow(grid, width, height, false).apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            isOutsideTouchable = true
            elevation = dp(6).toFloat()
        }
        altPopup = popup
        popup.showAsDropDown(anchor, anchor.width / 2 - width / 2, -(height + anchor.height + dp(4)))
    }

    /** 快捷符号 / 表情上屏：先把未上屏组合按原样落字，再插入内容。 */
    private fun insertQuickText(text: String) {
        if (composing.isNotEmpty()) commitRawComposing()
        currentInputConnection?.commitText(text, 1)
    }

    /** 粘贴：读取系统剪贴板纯文本并上屏；空剪贴板不做任何事。 */
    private fun pasteClipboard() {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
            ?: return
        val clip = clipboard.primaryClip ?: return
        if (clip.itemCount == 0) return
        val text = clip.getItemAt(0).coerceToText(this)?.toString().orEmpty()
        if (text.isEmpty()) return
        insertQuickText(text)
    }

    /** 撤销：优先走编辑器的撤销命令，不支持时退回 Ctrl+Z。 */
    private fun undoLast() {
        val ic = currentInputConnection ?: return
        val handled = runCatching {
            ic.performContextMenuAction(android.R.id.undo)
        }.getOrDefault(false)
        if (handled) return
        // 构造时就带 META_CTRL_ON：KeyEvent.metaState 是只读字段，不能事后赋值。
        val now = SystemClock.uptimeMillis()
        ic.sendKeyEvent(
            KeyEvent(now, now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_Z, 0, KeyEvent.META_CTRL_ON),
        )
        ic.sendKeyEvent(
            KeyEvent(now, now, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_Z, 0, KeyEvent.META_CTRL_ON),
        )
    }

    /**
     * 第二、三行 + 右侧回车列（回车跨两行）。
     *
     * 整幅与分栏、字母页与符号页都用这一个结构，所以回车永远在「首行退格的正下方」
     * 那一列，不会随页面/模式换位，也不会在右侧留下看起来像空键的空白格。
     */
    private fun rowsWithEnterColumn(rows: List<View>, containerWeight: Float, enterWeight: Float): View {
        val container = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val stack = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        rows.forEach { stack.addView(it) }
        container.addView(
            stack,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, containerWeight),
        )
        container.addView(enterKey(enterWeight, stretch = true))
        return container
    }

    /**
     * 回车键（右侧功能列 / 九宫格最后一格）。
     *
     * 中文输入态与中/英键共用同一套专属键色：这两个键都是「把当前中文组合收尾」的动作，
     * 亮起即代表键盘处于中文输入；英文 / 数字 / 符号态回到普通键配色，不再高亮。
     */
    private fun enterKey(weight: Float, stretch: Boolean = false): TextView {
        val state = DurnColors.keyColors(
            colors,
            function = false,
            chineseActive = chineseInputActive,
        )
        val tv = KeyTextView(this).apply {
            text = "↵"
            gravity = Gravity.CENTER
            setTextColor(state.glyph)
            textSize = 24f
            isClickable = true
            isFocusable = false
            // 与其它按键一致：统一由 playKeyFeedback 播放，避免系统默认音叠音。
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            elevation = dp(1).toFloat()
            background = keyBackground(state.fill, state.pressed)
            contentDescription = if (chineseInputActive) "回车，上屏中文候选" else "回车"
            setOnClickListener {
                playKeyFeedback(AudioManager.FX_KEYPRESS_RETURN)
                onEnter()
            }
        }
        tv.layoutParams = LinearLayout.LayoutParams(
            0,
            if (stretch) LinearLayout.LayoutParams.MATCH_PARENT else keyHeightPx,
            weight,
        )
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
        feedbackExecutor.shutdownNow()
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
        chineseActive: Boolean = false,
        sound: Int = AudioManager.FX_KEYPRESS_STANDARD,
        onTap: () -> Unit,
    ): TextView {
        val state = DurnColors.keyColors(colors, function = isFunction, chineseActive = chineseActive)
        val tv = KeyTextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(state.glyph)
            this.textSize = textSize
            isClickable = true
            isFocusable = false
            // 关闭系统默认点击音，改由 playKeyFeedback 按按键类型播放，避免叠音。
            isSoundEffectsEnabled = false
            isHapticFeedbackEnabled = true
            elevation = dp(1).toFloat()
            // 键帽三级（主键 / 功能键 / 中文态）与两档状态（静息 / 按下）都由 token 决定。
            background = keyBackground(state.fill, state.pressed)
            setOnClickListener {
                playKeyFeedback(sound)
                onTap()
            }
        }
        // 不设外边距：命中区域 = 整格（相邻键无死区），2dp 间距由背景 Insets 绘制。
        tv.layoutParams = LinearLayout.LayoutParams(0, keyHeightPx, weight)
        return tv
    }

    /**
     * 键背景：视觉上保留 2dp 间距，但触控命中区是整格。
     *
     * 主流输入法的键间「缝隙」只是绘制出来的，触摸时整格连续命中；此前 Durn 用
     * 真外边距，键与键之间留下 4dp 死区（360dp 屏上约占键宽 12%），点在缝里没有
     * 任何反应，表现为「按了没上屏 / 又要重按」。
     *
     * 按下态用 StateListDrawable 常驻切换，而不是只在触摸瞬间淡出的水波纹：
     * 手指按住（含长按连删）期间颜色一直保持，抬起即恢复，反馈可预期、可截图验证。
     */
    private fun keyBackground(fill: Int, pressed: Int): Drawable {
        val idle = InsetDrawable(rounded(fill), dp(2))
        val down = InsetDrawable(rounded(pressed), dp(2))
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), down)
            addState(intArrayOf(), idle)
        }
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

    /**
     * 数字 / 符号：字面优先。
     *
     *  - 组合串非空时数字一律累积到整串：密码、验证码、版本号、v2ex、fe80 必须
     *    保持一整串，不能被选词或分段提交切断（26 键手机没有编号候选，数字不做序号）。
     *  - 组合串不是拼音前缀（www / npm / user@example.com）时，符号也累积进整串。
     *  - 合法拼音后接符号仍按原文上屏再加符号（与桌面 handlePunctuation 一致）。
     */
    private fun onSymbol(symbol: String) {
        val raw = composing.toString()
        if (raw.isNotEmpty()) {
            val digit = symbol.length == 1 && symbol[0] in '0'..'9'
            if (digit) {
                composing.append(symbol)
                syncComposing()
                refreshCandidates()
                return
            }
            if (!isT9Mode() && LiteralPolicy.shouldAccumulateSymbol(raw, english)) {
                composing.append(LiteralPolicy.asciiSymbol(symbol))
                syncComposing()
                refreshCandidates()
                return
            }
            commitRawComposing()
        }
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
        // 九宫格：数字是拼音编码，空格照旧选首位候选。
        if (isT9Mode()) {
            val firstT9 = freshCandidates().firstOrNull()
            if (firstT9 != null) commitCandidate(firstT9) else commitRawComposing()
            return
        }
        // 候选可能是更早前缀的结果（快速连打时后台查询还没回来）：上屏前必须取当前串的候选，
        // 否则会把「你」+剩余「hao」这种半截结果上屏，表现为「上屏断/错字」。
        val raw = composing.toString()
        val first = freshCandidates().firstOrNull()
        // 字面优先：非拼音串、含数字符号的串、辅助候选都不能被空格改写；
        // 近键纠错候选只在「主动纠错」开启时才允许抢空格。
        if (LiteralPolicy.shouldCommitLiterallyOnSpace(raw, english, first, proactiveCorrection)) {
            // 合法但还没打完的拼音（zhongg）没有候选时只落原文；字面串连同空格一起上屏。
            val suffix = if (LiteralPolicy.isPinyinInputContext(raw, english)) "" else " "
            commitLiteral(raw + suffix)
            return
        }
        if (first != null) commitCandidate(first) else commitLiteral(raw)
    }

    private fun onEnter() {
        if (!english && composing.isNotEmpty()) {
            val raw = composing.toString()
            val first = freshCandidates().firstOrNull()
            if (isT9Mode()) {
                if (first != null) commitCandidate(first) else commitLiteral(raw)
                return
            }
            if (LiteralPolicy.shouldCommitLiterallyOnSpace(raw, english, first, proactiveCorrection)) {
                commitLiteral(raw)
            } else if (first != null) {
                commitCandidate(first)
            } else {
                commitLiteral(raw)
            }
            return
        }
        if (!sendDefaultEditorAction(true)) {
            sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
        }
    }

    /**
     * 取「与当前组合串一致」的候选：一致则直接用，过期则同步重算一次。
     * 同步重算只在空格/回车上屏时发生（native 查询通常 3–22ms），避免逐键路径阻塞；
     * 重算后仍为空则按原文上屏，与主流「无候选时空格落字」一致。
     */
    private fun freshCandidates(): List<ImeCandidate> {
        val snapshot = composing.toString()
        if (snapshot == candidatesFor) return candidates
        if (english || snapshot.isEmpty()) return emptyList()
        // 引擎仍在加载（首次弹出键盘的 ~0.6s 窗口）时不在这里同步重算：
        // 会与后台建索引抢锁造成输入线程卡顿，退回现有候选，关系校验仍在 commitCandidate 内。
        if (!ImeLexicon.isReady) return candidates
        val fresh = runCatching {
            if (isT9Mode()) ImeLexicon.candidatesT9(this, snapshot)
            else ImeLexicon.candidates(this, snapshot, nearKey = nearKeyEnabled)
        }.getOrElse { emptyList() }
        val resolved = fresh
        candidateGen += 1 // 在途的旧结果作废
        candidates = resolved
        candidatesFor = snapshot
        candidatesAuxiliary = isAuxiliaryOnly(resolved)
        renderCandidates()
        return resolved
    }

    /** 候选是否全部为「不能抢默认位」的辅助候选：简称 / 关闭主动纠错时的近键纠错。 */
    private fun isAuxiliaryOnly(list: List<ImeCandidate>): Boolean =
        list.isNotEmpty() && list.all { it.auxiliary || (it.corrected && !proactiveCorrection) }

    /** 整串字面上屏：不取候选、不纠错、不展开、不学习。 */
    private fun commitLiteral(text: String) {
        if (text.isNotEmpty()) currentInputConnection?.commitText(text, 1)
        candidateGen += 1
        composing.setLength(0)
        candidates = emptyList()
        candidatesFor = ""
        candidatesAuxiliary = false
        renderCandidates()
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
        // 候选与当前输入无关（渲染后用户又继续打了字）时不要硬上屏：
        // 放弃这次点击并刷新候选，避免把上一个前缀的词错落到当前位置。
        // 近键纠错 / 简称展开候选本来就不与输入串成前缀关系，跳过该校验。
        if (!candidate.corrected && !candidate.auxiliary &&
            query.isNotEmpty() && reading.isNotEmpty() &&
            !query.startsWith(reading) && !reading.startsWith(query)
        ) {
            refreshCandidates()
            return
        }
        currentInputConnection?.commitText(candidate.commitText, 1)
        // 频次统计读写 SharedPreferences，移到后台，避免每次选词都在输入线程做 IO。
        feedbackExecutor.execute { ImeUsageStore.bump(this, candidate.commitText) }
        // 纠错候选不写入引擎学习库：否则「误按 → 纠错 → 学习」会自我强化，污染词频。
        if (!candidate.corrected) ImeLexicon.learn(this, candidate.commitText)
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
            candidatesFor = ""
            candidatesAuxiliary = false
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
                // 近键纠错已并入 candidates：非法整串且无可信原词时插在 exact 之后。
                else ImeLexicon.candidates(this@DurnImeService, snapshot, nearKey = nearKeyEnabled)
            }.getOrDefault(emptyList())
            val auxiliary = isAuxiliaryOnly(result)
            val elapsed = SystemClock.uptimeMillis() - start
            main.post {
                if (gen != candidateGen) return@post
                candidates = result
                candidatesFor = snapshot
                candidatesAuxiliary = auxiliary
                lastRefreshMs = elapsed
                renderCandidates()
                Log.d(
                    "DurnIme",
                    "input=$snapshot candidates=${result.joinToString(",") { it.commitText }} ms=$elapsed" +
                        " top=${result.take(4).joinToString("|") { "${it.commitText}/${it.reading}/${it.strategy}/${it.frequency}/${it.score}" }}",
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
            else -> {
                val first = candidates.firstOrNull()
                val nearKeyDefault = proactiveCorrection && first?.corrected == true
                // 字面优先：空格不会选这个候选时，不能给它「默认上屏」的高亮。
                val literalSpace = !isT9Mode() && first != null &&
                    LiteralPolicy.shouldCommitLiterallyOnSpace(
                        query, english, first, proactiveCorrection,
                    )
                if (nearKeyDefault && !literalSpace) {
                    // 主动纠错生效：纠错词就是空格默认项，需要明确告诉用户会改写原文。
                    candidateBar.addView(hint("已纠错 · 空格上屏纠错词"))
                } else if (literalSpace) {
                    candidateBar.addView(
                        hint(
                            if (candidatesAuxiliary) "纠错/简称 · 点击上屏，空格原样"
                            else "字面 · 空格原样上屏",
                        ),
                    )
                } else if (candidatesAuxiliary) {
                    // 辅助候选（近键纠错 / 简称展开）只做展示：明确标注，且不占默认首位。
                    candidateBar.addView(hint("纠错/简称 · 点击上屏"))
                }
                candidates.forEachIndexed { index, candidate ->
                    val tv = TextView(this).apply {
                        text = candidate.text
                        textSize = 17f
                        setTextColor(if (candidate.isPhrase) accent else keyText)
                        gravity = Gravity.CENTER
                        setPadding(dp(10), dp(8), dp(10), dp(8))
                        // 首候选 = 空格默认上屏项：加一层品牌浅底，明确「空格会出哪个词」。
                        // 关闭主动纠错时，纠错候选退回辅助位，不加这层高亮。
                        val highlighted = index == 0 && !literalSpace &&
                            !candidate.auxiliary &&
                            (!candidate.corrected || proactiveCorrection)
                        background = candidateBackground(highlighted)
                        isClickable = true
                        setOnClickListener { commitCandidate(candidate) }
                    }
                    candidateBar.addView(tv)
                }
            }
        }
        // 右侧只显示键盘状态（拼音已在候选区首位），语音状态仍由 composeLabel 承担。
        updateCandidateChrome()
        main.post { updateMoreKey() }
    }

    /**
     * 候选按压反馈：按下统一铺品牌浅底（与首候选「空格默认项」同一语义），
     * 未按下的首候选保持浅底、其余透明；候选行是可点区域，不能只有文字变色。
     */
    private fun candidateBackground(highlighted: Boolean): Drawable {
        val idle = if (highlighted) rounded(colors.brandSubtle) else ColorDrawable(Color.TRANSPARENT)
        val down = rounded(colors.brandSubtle)
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), down)
            addState(intArrayOf(), idle)
        }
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
