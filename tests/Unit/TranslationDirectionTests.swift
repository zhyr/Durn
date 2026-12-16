import AppKit
import CoreGraphics
import Foundation
import DurnInputService
import DurnProtocol

// 2026-12 修正方向的回归：截图翻译只走系统 OCR + 系统翻译、中文原文不硬翻、
// 框选区域换算真实、第二列系统优先且 AI 有硬超时。

private func translationRunAsync(timeout: TimeInterval = 5,
                                 _ body: @escaping () async -> Void) throws {
    var finished = false
    Task {
        await body()
        finished = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !finished && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    try expect(finished, "异步断言未在 \(timeout)s 内完成")
}

private func translationOutcome(_ status: String,
                                _ translated: String = "") -> DurnTranslationOutcome {
    DurnTranslationOutcome(channel: "apple", status: status, translated: translated,
                           detail: "单测构造")
}

private func chatResult(ok: Bool, status: String = "ok", httpCode: Int = 200,
                        answer: String = "", detail: String = "") -> DurnAIChatResult {
    DurnAIChatResult(ok: ok, status: status, httpCode: httpCode,
                     elapsedMilliseconds: 1, answer: answer,
                     endpoint: "http://127.0.0.1:11434/api/chat", detail: detail)
}

let translationDirectionSuite = TestSuite(name: "TranslationDirection", cases: [
    TestCase(name: "ocr_sanity_rejects_garbage_and_caps_huge_regions") {
        let empty = DurnOCRSanity.evaluate([])
        try expect(empty.rejected && empty.text.isEmpty, "空结果必须拒绝")

        let noise = DurnOCRSanity.evaluate(["— — —", "••••", "////"])
        try expect(noise.rejected && noise.text.isEmpty, "纯符号 / 乱码必须拒绝翻译")

        let mixed = DurnOCRSanity.evaluate(["  第一行  ", "", "Second line"])
        try expect(!mixed.rejected, "中英混排必须可用")
        try expectEqual(mixed.text, "第一行\nSecond line")
        try expectEqual(mixed.lineCount, 2, "空行不能算一行")

        let huge = (0..<80).map { _ in String(repeating: "汉", count: 40) }
        let capped = DurnOCRSanity.evaluate(huge)
        try expect(!capped.rejected, "文字多但仍是文字")
        try expect(capped.truncated, "超大区域必须截断")
        try expect(capped.text.count <= DurnOCRSanity.maxCharacters,
                   "截断后长度 \(capped.text.count) 超过上限")
    },

    TestCase(name: "chinese_source_is_not_forced_through_translation") {
        try expect(DurnTranslationProviders.isPredominantlyChinese("今天天气很好"),
                   "中文原文必须识别为中文")
        try expect(DurnTranslationProviders.isPredominantlyChinese("中文，标点！"),
                   "标点不改变中文判定")
        try expect(!DurnTranslationProviders.isPredominantlyChinese("Hello World"),
                   "英文不能当中文")
        try expect(!DurnTranslationProviders.isPredominantlyChinese("Hello 世界"),
                   "英文占多数时不算中文")
        try expect(!DurnTranslationProviders.isPredominantlyChinese(""),
                   "空文本不能算中文")
        try expect(!DurnTranslationProviders.isPredominantlyChinese("123456"),
                   "纯数字不能算中文")
    },

    TestCase(name: "region_target_picks_screen_and_converts_to_pixels") {
        let screens = [
            DurnScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               backingScaleFactor: 2, displayID: 1),
            DurnScreenGeometry(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                               backingScaleFactor: 1, displayID: 2)
        ]
        let main = DurnCaptureRegion.target(
            appKitRect: CGRect(x: 100, y: 800, width: 200, height: 100), screens: screens)
        try expectEqual(main?.displayID, 1)
        try expectEqual(main?.pixelRect, CGRect(x: 200, y: 0, width: 400, height: 200),
                        "主屏 Retina 必须乘 2")

        let external = DurnCaptureRegion.target(
            appKitRect: CGRect(x: -1820, y: 800, width: 200, height: 100), screens: screens)
        try expectEqual(external?.displayID, 2, "外接屏必须抓对应屏幕")
        try expectEqual(external?.pixelRect, CGRect(x: 100, y: 180, width: 200, height: 100),
                        "外接屏按自身 frame 与缩放换算")

        // 屏幕之间有缝隙时，跨屏选区任何一块都覆盖不足一半 → 明确失败。
        let gapped = [
            DurnScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               backingScaleFactor: 2, displayID: 1),
            DurnScreenGeometry(frame: CGRect(x: 2000, y: 0, width: 1000, height: 900),
                               backingScaleFactor: 2, displayID: 3)
        ]
        try expect(DurnCaptureRegion.target(
            appKitRect: CGRect(x: 1200, y: 100, width: 1000, height: 100),
            screens: gapped) == nil, "跨屏框选必须返回 nil，不能静默抓错屏")
    },

    TestCase(name: "english_chain_prefers_system_and_skips_ai") {
        var aiCalls = 0
        var outcome: DurnEnglishTranslationResult?
        try translationRunAsync {
            outcome = await DurnEnglishTranslationChain.resolve(
                text: "今天天气很好",
                systemStatus: .ready,
                system: { translationOutcome("ok", "The weather is nice today") },
                aiConfigured: true,
                ai: {
                    aiCalls += 1
                    return chatResult(ok: true, answer: "AI row")
                })
        }
        try expectEqual(outcome?.source, .system, "系统翻译可用时必须用系统翻译")
        try expectEqual(outcome?.rows, ["The weather is nice today"])
        try expectEqual(aiCalls, 0, "系统翻译成功时不得再请求 AI")
    },

    TestCase(name: "english_chain_uses_ai_only_after_system_is_unavailable") {
        var outcome: DurnEnglishTranslationResult?
        try translationRunAsync {
            outcome = await DurnEnglishTranslationChain.resolve(
                text: "今天天气很好",
                systemStatus: .needsDownload,
                system: { translationOutcome("languagePackMissing") },
                aiConfigured: true,
                ai: { chatResult(ok: true, answer: "1. The weather is nice\n2. Nice weather today") })
        }
        try expectEqual(outcome?.source, .ai)
        try expectEqual(outcome?.rows, ["The weather is nice", "Nice weather today"],
                        "AI 结果必须去掉编号")
    },

    TestCase(name: "english_chain_reports_short_reason_without_ai") {
        var outcome: DurnEnglishTranslationResult?
        try translationRunAsync {
            outcome = await DurnEnglishTranslationChain.resolve(
                text: "今天天气很好",
                systemStatus: .needsDownload,
                system: { translationOutcome("languagePackMissing") },
                aiConfigured: false,
                ai: { chatResult(ok: false) })
        }
        try expectEqual(outcome?.source, DurnEnglishTranslationSource.none)
        try expectEqual(outcome?.rows, [String]())
        try expectEqual(outcome?.message, "系统语言包未下载，到系统设置下载")
    },

    TestCase(name: "english_chain_maps_ai_404_to_clear_message") {
        var outcome: DurnEnglishTranslationResult?
        try translationRunAsync {
            outcome = await DurnEnglishTranslationChain.resolve(
                text: "今天天气很好",
                systemStatus: .needsDownload,
                system: { translationOutcome("languagePackMissing") },
                aiConfigured: true,
                ai: { chatResult(ok: false, status: "httpError", httpCode: 404,
                                 detail: "HTTP 404：model not found") })
        }
        try expect(outcome?.message?.contains("AI 模型未安装") == true,
                   "404 必须翻译成使用者能懂的原因：\(outcome?.message ?? "nil")")    },

    TestCase(name: "english_chain_hard_timeout_ends_pending_state") {
        let started = Date()
        var outcome: DurnEnglishTranslationResult?
        try translationRunAsync(timeout: 3) {
            outcome = await DurnEnglishTranslationChain.resolve(
                text: "今天天气很好",
                systemStatus: .needsDownload,
                system: { translationOutcome("languagePackMissing") },
                aiConfigured: true,
                ai: {
                    // 模拟不响应取消的慢模型：30s 后才返回。
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    return chatResult(ok: true, answer: "too late")
                },
                aiDeadline: 0.3)
        }
        let elapsed = Date().timeIntervalSince(started)
        try expect(elapsed < 2.5, "硬超时必须在 2.5s 内结束，实际 \(elapsed)s")
        try expectEqual(outcome?.rows, [], "超时不能拿迟到的结果冒充")
        try expect(outcome?.message?.contains("AI 响应超时") == true,
                   "超时必须给出短原因：\(outcome?.message ?? "nil")")
    },

    TestCase(name: "english_translation_parsing_filters_noise") {
        let parsed = DurnEnglishTranslationChain.parseRows(
            "1. Good morning\n- Good morning\n\"Have a nice day\"\n\n4. See you")
        try expectEqual(parsed, ["Good morning", "Have a nice day", "See you"],
                        "去编号 / 去重 / 去引号 / 空行跳过")
        try expectEqual(DurnEnglishTranslationChain.parseRows(""), [])
        try expectEqual(DurnEnglishTranslationChain.rows(fromSystemTranslation: "Hello\n\nWorld"),
                        ["Hello", "World"])
        try expect(DurnEnglishTranslationChain.shouldTranslate("hello") == false,
                   "英文候选不需要翻译")
        try expect(DurnEnglishTranslationChain.shouldTranslate("你好") == true,
                   "中文候选需要翻译")
    },

    TestCase(name: "screenshot_translation_never_allows_llm_fallback") {
        var settings = DurnQuickTranslateSettings.default
        settings.allowLLMForSelection = true
        try expect(!DurnQuickTranslateChain.allowsLLMFallback(action: .screenshot,
                                                               settings: settings),
                   "截图翻译即便打开「允许 LLM 兜底」也不能走 AI")
        try expect(DurnQuickTranslateChain.allowsLLMFallback(action: .selection,
                                                              settings: settings),
                   "选中翻译按用户设置走兜底")
        settings.allowLLMForSelection = false
        try expect(!DurnQuickTranslateChain.allowsLLMFallback(action: .selection,
                                                               settings: settings),
                   "默认不得用 AI 冒充系统翻译")
    },

    TestCase(name: "system_and_ai_failure_messages_are_user_facing") {
        try expectEqual(DurnTranslationProviders.failureMessage(
            translationOutcome("languagePackMissing")),
            "系统翻译语言包未下载，请到系统设置下载后再试")
        try expectEqual(DurnTranslationProviders.failureMessage(
            translationOutcome("unsupportedPair")), "系统翻译不支持这个语言对")
        try expectEqual(DurnTranslationProviders.failureMessage(
            translationOutcome("requestFailed")), "系统翻译失败")
        try expectEqual(DurnEnglishTranslationChain.conciseAIMessage(
            chatResult(ok: false, status: "invalidURL")), "AI 服务地址无效")
        try expectEqual(DurnEnglishTranslationChain.conciseAIMessage(
            chatResult(ok: false, status: "requestFailed",
                       detail: "对话请求失败：The request timed out.")), "AI 响应超时")
        try expectEqual(DurnEnglishTranslationChain.conciseAIMessage(
            chatResult(ok: false, status: "emptyAnswer")), "AI 没有返回译文")
    },

    TestCase(name: "ax_selection_classifies_every_boundary") {
        func outcome(_ snapshot: DurnAXSelectionSnapshot,
                     trusted: Bool = true, ownApp: Bool = false) -> DurnAXSelectionOutcome {
            DurnAXSelectionProbe.classify(trusted: trusted, isOwnApp: ownApp,
                                          snapshot: snapshot)
        }
        try expectEqual(outcome(.init(selectedText: "Hello")),
                        .text("Hello", source: .focusedElement))
        try expectEqual(outcome(.init(appSelectedText: "Page text")),
                        .text("Page text", source: .application))
        try expectEqual(outcome(.init(focusedRole: "AXTextArea")), .emptyWithTextElement)
        try expectEqual(outcome(.init(focusedRole: "AXImage")), .emptyWithoutTextElement)
        try expectEqual(outcome(.init(selectedRangeLength: 12)), .selectionAcrossElements)
        try expectEqual(outcome(.init(focusedRole: "AXTextField",
                                      focusedSubrole: "AXSecureTextField")), .secureField)
        try expectEqual(outcome(.init(), trusted: false), .notTrusted)
        try expectEqual(outcome(.init(selectedText: "own"), ownApp: true), .ownApp)
        try expectEqual(outcome(.init(focusedRole: "AXTextArea",
                                      focusError: "这个应用不支持辅助功能读取")),
                        .unreadable("这个应用不支持辅助功能读取"))
        // 密码框即便有选区也不能被当成普通文本。
        try expectEqual(outcome(.init(focusedSubrole: "AXSecureTextField",
                                      selectedText: "secret")), .secureField)
        try expect(!DurnAXSelectionOutcome.secureField.shouldFallBackToOCR,
                   "密码框不能退回 OCR 硬读")
        try expect(DurnAXSelectionOutcome.notTrusted.shouldFallBackToOCR,
                   "没权限时应退回框选截图而不是静默失败")
        try expectEqual(DurnAXSelectionOutcome.emptyWithTextElement.shortReason,
                        "没有选中文字")
    },

    TestCase(name: "long_text_is_chunked_by_paragraph_not_truncated") {
        let paragraph = String(repeating: "这是一段中文。", count: 60)   // 420 字
        let text = [paragraph, paragraph, paragraph].joined(separator: "\n\n")
        let chunks = DurnTranslationProviders.DurnTextChunker.chunks(text)
        try expect(chunks.count >= 2, "长文本必须分段，不能一次塞进去")
        try expect(chunks.allSatisfy { $0.text.count <= 800 }, "单段不能超过上限")
        try expectEqual(chunks.filter { $0.separatorAfter == "\n\n" }.count, 2,
                        "段落之间的空行必须保留")
        try expect(chunks[0].text.hasPrefix("这是一段中文。"), "段落必须从头开始")

        let longLine = String(repeating: "句子一句。", count: 400)      // 1600 字单行
        let lineChunks = DurnTranslationProviders.DurnTextChunker.chunks(longLine)
        try expect(lineChunks.count >= 2, "超长单行必须按句切开")
        try expect(lineChunks.allSatisfy { $0.text.count <= 800 }, "切句后仍不能超上限")
        try expect(lineChunks.allSatisfy { $0.text.hasSuffix("。") },
                   "切点应落在句号后，不能切一半")
    },

    TestCase(name: "ax_translation_rejects_absurdly_long_selection") {
        let tooLong = String(repeating: "字",
                             count: DurnTranslationProviders.DurnTextChunker.maxCharacters + 1)
        var outcome: DurnTranslationOutcome?
        try translationRunAsync {
            outcome = await DurnTranslationProviders.appleTranslate(tooLong)
        }
        try expectEqual(outcome?.status, "tooLong")
        try expect(outcome?.detail.contains("缩小选区") == true, "必须告诉用户缩小选区")
    }
])
