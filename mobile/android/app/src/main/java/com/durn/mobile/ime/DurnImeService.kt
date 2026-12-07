package com.durn.mobile.ime

import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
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
    private var dark = false

    private val prefs by lazy { getSharedPreferences("durn_ime", Context.MODE_PRIVATE) }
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

    override fun onCreateInputView(): View {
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
        candidateRow.addView(
            ImageView(this).apply {
                setImageResource(R.drawable.durn_brand)
                scaleType = ImageView.ScaleType.CENTER_INSIDE
                setPadding(dp(4), dp(5), dp(6), dp(5))
                contentDescription = "启椟 Durn"
            },
            LinearLayout.LayoutParams(dp(34), LinearLayout.LayoutParams.MATCH_PARENT),
        )
        // 图标旁的设置按钮：点击跳转启椟 App 的键盘设置页（durn://keyboard）。
        candidateRow.addView(
            TextView(this).apply {
                text = "⚙"
                textSize = 17f
                gravity = Gravity.CENTER
                setTextColor(subText)
                isClickable = true
                isFocusable = false
                contentDescription = "启椟设置"
                setOnClickListener { openSettings() }
            },
            LinearLayout.LayoutParams(dp(32), LinearLayout.LayoutParams.MATCH_PARENT),
        )
        candidateRow.addView(
            HorizontalScrollView(this).apply {
                isHorizontalScrollBarEnabled = false
                addView(candidateBar)
            },
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f),
        )
        // 状态信息（拼音 / 分栏 / 数字 / 语音）并入候选栏右侧，不再单独占一行。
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
        // 切换目标输入框时清空未上屏的拼音，避免把旧组合带到新输入框。
        composing.setLength(0)
        candidates = emptyList()
        if (::candidateBar.isInitialized) showIntroBriefly()
    }

    override fun onFinishInput() {
        super.onFinishInput()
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
        if (!numeric) {
            val row1 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (ch in "qwertyuiop") {
                row1.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            }
            // 删除键固定在键盘右上角。
            row1.addView(backspaceKey(1.35f))
            keyboardHost.addView(row1)
            // 字母区占满整幅，回车键统一放在底部功能行。
            val letters = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            // 第二、三行向中间收缩，模拟物理键盘错位。
            letters.addView(letterRow("asdfghjkl", 0.25f, 0.25f))
            letters.addView(thirdLetterRowFull())
            keyboardHost.addView(letters)
        } else {
            keyboardHost.addView(numericTopRow("1234567890"))
            keyboardHost.addView(charRow("-/:;()&@¥%"))
            keyboardHost.addView(charRow("，。？！、…'\"~="))
        }
    }

    /** 整幅第三行：整体右移半键；中文为 zxcvbnm，英文在左侧加 Shift。 */
    private fun thirdLetterRowFull(): View {
        if (!english) return letterRow("zxcvbnm", 1.75f, 0.75f)
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), 0.5f))
        row.addView(shiftKey(1.3f))
        for (ch in "zxcvbnm") {
            row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
        }
        row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), 0.7f))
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

    private fun buildSplitLayout() {        val container = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val left = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val right = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        if (!numeric) {
            left.addView(letterRow("qwert", 0f, 0f))
            // 第二、三行向中间收缩，模拟物理键盘错位。
            left.addView(letterRow("asdfg", 0.25f, 0.25f))
            if (english) {
                val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                row.addView(View(this), LinearLayout.LayoutParams(0, dp(52), 0.5f))
                row.addView(shiftKey(1.0f))
                for (ch in "zxcvb") {
                    row.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
                }
                left.addView(row)
            } else {
                left.addView(letterRow("zxcvb", 1.0f, 0f))
            }

            val rightTop = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (ch in "yuiop") {
                rightTop.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            }
            rightTop.addView(backspaceKey(1.35f))
            right.addView(rightTop)
            // 回车键移到底部功能行后，右半区每行按 5 个键宽排布，l / ，与其他键等宽。
            right.addView(letterRow("hjkl", 0.5f, 0.5f))
            val lastRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            // 仅保留 n、m 与逗号（去掉句号）；第三行整体右移半键。
            lastRow.addView(View(this), LinearLayout.LayoutParams(0, dp(52), 1.5f))
            for (ch in "nm") {
                lastRow.addView(keyView(letterLabel(ch), 1f) { onLetter(ch) })
            }
            lastRow.addView(keyView("，", 1f) { onSymbol("，") })
            lastRow.addView(View(this), LinearLayout.LayoutParams(0, dp(52), 0.5f))
            right.addView(lastRow)
        } else {
            left.addView(numericRow("12345"))
            left.addView(charRow("-/:;("))
            left.addView(charRow("，。？！="))

            right.addView(numericTopRow("67890"))
            right.addView(charRow(")&@¥%"))
            right.addView(charRow("、…'\"~"))
        }
        container.addView(left, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        container.addView(
            View(this),
            LinearLayout.LayoutParams(dp(22), 1),
        )
        container.addView(right, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        keyboardHost.addView(container)
    }

    /** 无删除键的字母行。 */
    private fun letterRow(letters: String, leftSpacer: Float, rightSpacer: Float): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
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

    /** 数字首行：1–0，删除键在右上角。 */
    private fun numericTopRow(digits: String): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in digits) {
            row.addView(keyView(ch.toString(), 1f, 20f) { onSymbol(ch.toString()) })
        }
        row.addView(backspaceKey(1.35f))
        return row
    }

    private fun numericRow(digits: String): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in digits) {
            row.addView(keyView(ch.toString(), 1f, 20f) { onSymbol(ch.toString()) })
        }
        return row
    }

    private fun charRow(symbols: String): LinearLayout {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (ch in symbols) {
            row.addView(keyView(ch.toString(), 1f, 18f) { onSymbol(ch.toString()) })
        }
        return row
    }

    private fun bottomRow(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        modeKey = keyView(if (english) "EN" else "中", 1.2f, 15f, isFunction = true) {
            english = !english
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
        row.addView(keyView("空格", 3.36f, 15f, sound = AudioManager.FX_KEYPRESS_SPACEBAR) { onSpace() })
        micKey = keyView("语音", 2.44f, 14f, isFunction = true) { onMic() }
        row.addView(micKey)
        // 回车键统一收进底部功能行（九宫格已在网格内自带 ↵）。
        if (!isT9Mode()) row.addView(enterKey(1.3f))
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
        // 整个输入容器切换为语音输入状态。
        showVoicePanel()
        DurnAsrBackend.start(
            context = this,
            noteId = "ime_${System.currentTimeMillis()}",
            onState = { state, message, progress ->
                main.post {
                    if (micActive && generation == micGeneration) {
                        composeLabel.text = when (state) {
                            "downloading" -> "下载语音模型 $progress% · $message"
                            "preparing" -> "正在加载本地模型…"
                            "recording" -> "正在听…"
                            else -> message
                        }
                    }
                }
            },
            onPartial = { text ->
                main.post {
                    if (micActive && generation == micGeneration) {
                        composeLabel.text = "正在听…"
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
            text = "正在听，请说话…"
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
        startVoiceWave()
    }

    private fun startVoiceWave() {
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
        stopVoiceWave()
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
        if (composing.isEmpty()) {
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
        if (composing.isNotEmpty()) {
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
        currentInputConnection?.commitText(candidate.commitText, 1)
        ImeUsageStore.bump(this, candidate.commitText)
        ImeLexicon.learn(this, candidate.commitText)
        composing.setLength(0)
        candidates = emptyList()
        refreshCandidates()
    }

    private fun refreshCandidates() {
        val start = SystemClock.uptimeMillis()
        candidates = when {
            english || composing.isEmpty() -> emptyList()
            isT9Mode() -> ImeLexicon.candidatesT9(this, composing.toString())
            else -> ImeLexicon.candidates(this, composing.toString())
        }
        lastRefreshMs = SystemClock.uptimeMillis() - start
        renderCandidates()
        if (composing.isNotEmpty()) {
            Log.d(
                "DurnIme",
                "input=$composing candidates=${candidates.joinToString(",") { it.commitText }} ms=$lastRefreshMs",
            )
        }
    }

    private fun renderCandidates() {
        candidateBar.removeAllViews()
        val query = composing.toString()
        when {
            query.isEmpty() -> {
                // 启动提示仅演示 3 秒，之后候选区留空；语音转写期间由 showTranscript 接管。
                if (introVisible && !english && !numeric && !micActive) {
                    candidateBar.addView(hint("启椟拼音 · 输入拼音后点击候选上屏"))
                }
            }
            candidates.isEmpty() -> candidateBar.addView(
                hint(
                    if (!ImeLexicon.isReady && !isT9Mode()) "$query · 词典加载中…"
                    else "$query · 无匹配，空格上屏原文",
                ),
            )
            else -> candidates.forEach { candidate ->
                val tv = TextView(this).apply {
                    text = candidate.text
                    textSize = 17f
                    setTextColor(if (candidate.isPhrase) accent else keyText)
                    gravity = Gravity.CENTER
                    setPadding(dp(14), dp(8), dp(14), dp(8))
                    isClickable = true
                    setOnClickListener { commitCandidate(candidate) }
                }
                candidateBar.addView(tv)
            }
        }
        if (query.isNotEmpty() && !english && !numeric) {
            // 醒目显示当前键入的拼音/数字，便于发现按错的键。
            composeLabel.text = query
            composeLabel.textSize = 17f
            composeLabel.setTextColor(keyText)
        } else {
            composeLabel.textSize = 12f
            composeLabel.setTextColor(subText)
            composeLabel.text = when {
                english -> "EN"
                numeric -> "数字"
                split -> "分栏"
                isT9Mode() -> "9键"
                else -> ""
            }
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
