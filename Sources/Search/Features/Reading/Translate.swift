import AppKit
import SwiftUI
import Translation
import TranslationRules
import WebKit

// Translate Page, on this Mac only (idea 131).
//
// A script in Search's own world — never the page's — reads the page's
// words: text, and the title, alt, placeholder and aria-label attributes,
// in the page, its open shadow roots and every frame, other sites' frames
// included (each frame gets the script of its own, see TranslateRelay).
// Code, fields, editable areas and whatever the page marks translate="no"
// or .notranslate are left alone. The words go to Apple's Translation
// framework, which runs its models on this Mac once a language is
// downloaded; nothing in this path touches the network. What comes back
// is put in the same text nodes and attributes: no element is added or
// removed, so pages that hold on to their nodes (React and the like) keep
// working, and Show Original puts back exactly what was there.
//
// Order: what is on screen first, in slices, each put back as it comes.
// A paragraph's inline text goes as one sentence, its links and bold
// marked with [1], [2]… so each piece goes back to its own node; when the
// translation loses a mark, the pieces go one by one instead. A string
// seen twice is translated once. Each block long enough to tell is
// checked for its own language: an English quote on a French page stays
// as it is, a German one is translated from German. What the page adds
// later (a MutationObserver) follows, until Show Original, the next page,
// or the tab going to sleep.
//
// Off unless switched on in Settings › General, and not there before
// macOS 15. A private tab can translate; nothing it does is remembered.

/// What a tab's translation is doing, for the sign beside its title.
struct TranslationMark: Equatable {
    enum Phase: Equatable {
        case working
        case done
        case failed(String)
    }
    /// The page's language, once known (a minimal identifier: "fr").
    var from: String?
    var to: String
    var phase: Phase

    var failed: Bool { if case .failed = phase { return true } else { return false } }
}

@MainActor
final class PageTranslator {
    /// The languages translated as their pages open (Settings lists them).
    static let alwaysKey = "translate.always"

    /// macOS 15 has the framework's sessions; before, the feature isn't there.
    static var available: Bool {
        if #available(macOS 15, *) { return true }
        return false
    }
    static var enabled: Bool { available }

    static func targetName(_ choice: String) -> String {
        TranslationLanguage.name(TranslationLanguage.code(TranslationLanguage.preferredTarget(choice)))
    }

    nonisolated static func supportedCodes() async -> [String] {
        guard #available(macOS 15, *) else { return [] }
        let supported = await LanguageAvailability().supportedLanguages
        return Set(supported.map(TranslationLanguage.code)).sorted {
            TranslationLanguage.name($0).localizedStandardCompare(TranslationLanguage.name($1)) == .orderedAscending
        }
    }

    /// The bench and window fixtures can exercise the page side without
    /// downloading language models or changing another window's translator.
    enum Engine { case system, markers }

    // MARK: - starting and stopping

    private weak var tab: Tab?
    private weak var web: WKWebView?
    let target: Locale.Language
    private(set) var source: Locale.Language?
    private var task: Task<Void, Never>?
    private var jobs: AsyncStream<WKFrameInfo?>.Continuation?
    /// Every frame given the script, to put back on Show Original.
    private var frames: [WKFrameInfo] = []
    /// One per source language; nil where a language can't be done.
    private var sessions: [String: (any TextTranslating)?] = [:]
    private var leases: [AnyObject] = []
    private let worker = TranslationWorker()
    /// What the last run measured, for the bench.
    private(set) var report: [String: Any] = [:]
    private var reportReply: PageReply<[String: Any]>?
    private let engine: Engine

    private init(tab: Tab, target: Locale.Language) {
        self.tab = tab
        self.web = tab.built
        engine = tab.services.translation
        self.target = target
    }

    /// Translates the tab's page into `target`, and keeps translating what
    /// the page adds until Show Original or the page goes.
    @discardableResult
    static func start(_ tab: Tab, to requested: Locale.Language? = nil,
                      reply: PageReply<[String: Any]>? = nil) -> PageTranslator? {
        let target = requested ?? TranslationLanguage.preferredTarget(tab.services.prefs.translateTarget)
        tab.translator?.end(restore: true)
        guard enabled, tab.built != nil else {
            reply?.answer(["error": enabled ? "no page" : "off"])
            return nil
        }
        let translator = PageTranslator(tab: tab, target: target)
        translator.reportReply = reply
        tab.translator = translator
        tab.translation = TranslationMark(from: nil, to: TranslationLanguage.code(target), phase: .working)
        let (stream, continuation) = AsyncStream<WKFrameInfo?>.makeStream()
        translator.jobs = continuation
        translator.task = Task { @MainActor in
            await translator.run(stream)
        }
        return translator
    }

    /// Show Original (restore), or the page going (no page to restore).
    func end(restore: Bool) {
        task?.cancel()
        jobs?.finish()
        jobs = nil
        for lease in leases { (lease as? Closable)?.close() }
        leases = []
        if let tab, tab.translator === self {
            tab.translator = nil
            if tab.translation?.failed != true { tab.translation = nil }
        }
        if restore, let web {
            let frames = self.frames
            Task { @MainActor in
                for frame in [nil] + frames.map(Optional.some) {
                    _ = try? await web.callAsyncJavaScript(PageTranslator.restoreCall, in: frame, contentWorld: Web.world)
                }
            }
        }
        finish()
    }

    /// The page, or one of its frames, changed its words.
    func changed(in frame: WKFrameInfo?) { jobs?.yield(frame) }

    /// A frame that loaded while the page is translated, or after.
    func arrived(_ frame: WKFrameInfo) { jobs?.yield(frame) }

    private func finish() {
        let reply = reportReply
        reportReply = nil
        reply?.answer(report)
    }

    // MARK: - the run

    private func run(_ stream: AsyncStream<WKFrameInfo?>) async {
        guard !Task.isCancelled, let web, let tab else { finish(); return }
        let start = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
        report = ["target": TranslationLanguage.code(target), "units": 0, "parts": 0, "requests": 0, "sent": 0,
                  "cached": 0, "applied": 0, "kept": 0, "chars": 0, "frames": 0, "rounds": 0, "languages": [String: Int]()]
        do {
            async let hint = try? web.callAsyncJavaScript("return document.documentElement.lang || ''", contentWorld: Web.world) as? String
            let first = try await collect(nil, injecting: true)
            report["collectMs"] = ms()
            guard let from = try await worker.source(of: first, hint: hint) else {
                throw Failure("Search couldn't tell which language this page is in")
            }
            // A page call comes back even after end() cancelled the run, and
            // end() is the only way a translator loses its tab: from here a
            // run that's been let go of writes nothing.
            try Task.checkCancellation()
            source = from
            report["source"] = TranslationLanguage.code(from)
            tab.translation = TranslationMark(from: TranslationLanguage.code(from), to: TranslationLanguage.code(target), phase: .working)
            // The page's own language must be there to begin with: this is
            // where the download sheet comes up, or where "can't" is said.
            if !TranslationLanguage.same(from, target) {
                sessions[TranslationLanguage.code(from)] = try await session(from: from, main: true)
            }
            try await process(first, in: nil, started: start)
            // Every frame that said it's there, other sites' included.
            for frame in tab.translateFrames {
                try await frameRound(frame)
            }
            try Task.checkCancellation()
            report["fullMs"] = ms()
            if (report["applied"] as? Int ?? 0) == 0, TranslationLanguage.same(from, target) {
                throw Failure("This page is already in \(TranslationLanguage.name(TranslationLanguage.code(target)))")
            }
            tab.translation?.phase = .done
            finish()
            // Then whatever the page adds or changes, frame by frame.
            for await frame in stream {
                if Task.isCancelled { break }
                if let frame { try await frameRound(frame) } else { try await process(collect(nil), in: nil) }
                report["rounds"] = (report["rounds"] as? Int ?? 0) + 1
            }
        } catch is CancellationError {
            // Show Original, or the page went.
        } catch {
            guard tab.translator === self, !Task.isCancelled else { return }
            let message = (error as? Failure)?.message ?? PageTranslator.describe(error, from: source, to: target)
            report["error"] = message
            report["errorDetail"] = "\(error)"
            // The mark first: the sign says why as the run ends.
            tab.failTranslation(TranslationMark(from: source.map(TranslationLanguage.code), to: TranslationLanguage.code(target), phase: .failed(message)))
            end(restore: true)
        }
    }

    /// A frame's words: the script first, if it hasn't it yet. A frame
    /// that's gone is let go of quietly.
    private func frameRound(_ frame: WKFrameInfo) async throws {
        let units: [TranslationUnit]
        do {
            units = try await collect(frame, injecting: true)
        } catch {
            tab?.translateFrames.removeAll { $0 === frame }
            return
        }
        if !frames.contains(where: { $0 === frame }) {
            frames.append(frame)
            report["frames"] = frames.count
        }
        try await process(units, in: frame)
    }

    // MARK: - the page's words

    private func collect(_ frame: WKFrameInfo?, injecting: Bool = false) async throws -> [TranslationUnit] {
        guard let web else { return [] }
        let call = (injecting ? PageTranslator.script + ";\n" : "") + "return window.__searchTr ? __searchTr.collect() : []"
        let raw = try await web.callAsyncJavaScript(call, in: frame, contentWorld: Web.world) as? [Any] ?? []
        return raw.compactMap { item in
            guard let row = item as? [Any], row.count == 4, let id = (row[0] as? NSNumber)?.intValue,
                  let parts = row[1] as? [String], let gaps = row[2] as? [Any], let fixed = row[3] as? [Any] else { return nil }
            return TranslationUnit(id: id, parts: parts, gaps: gaps.map { ($0 as? NSNumber)?.boolValue ?? false },
                                   fixed: fixed.map { ($0 as? NSNumber)?.boolValue ?? false })
        }
    }

    /// Units in slices — a small one first, for what is on screen — each
    /// sorted by language, translated and put back before the next.
    private func process(_ units: [TranslationUnit], in frame: WKFrameInfo?, started: Date? = nil) async throws {
        guard !units.isEmpty, let web else { return }
        let page = TranslationLanguage.code(source ?? target)
        var index = 0
        while let slice = try await worker.slice(units, startingAt: index, page: page) {
            try Task.checkCancellation()
            index = slice.range.upperBound
            count("units", slice.range.count)
            count("parts", slice.parts)
            count("chars", slice.characters)
            var out: [Int: [String]] = [:]
            var counts = report["languages"] as? [String: Int] ?? [:]
            for (language, group) in slice.groups {
                counts[language, default: 0] += group.count
                guard let session = try await translator(for: language) else {
                    count("kept", group.count)
                    continue
                }
                let result = try await worker.translate(group, language: language, with: session)
                count("cached", result.cached)
                count("requests", result.requests)
                count("sent", result.sent)
                if result.unjoined > 0 { count("unjoined", result.unjoined) }
                for (unit, parts) in zip(group, result.pieces) { out[unit.id] = parts }
            }
            try Task.checkCancellation()
            report["languages"] = counts
            let pairs: [[Any]] = units[slice.range].map { unit in
                [NSNumber(value: unit.id), out[unit.id].map { $0 as Any } ?? NSNull()]
            }
            let applied = try await web.callAsyncJavaScript("return window.__searchTr ? __searchTr.apply(pairs) : 0",
                                                            arguments: ["pairs": pairs], in: frame, contentWorld: Web.world)
            count("applied", (applied as? NSNumber)?.intValue ?? 0)
            if let started, slice.range.lowerBound == 0 {
                report["firstSliceMs"] = Int(Date().timeIntervalSince(started) * 1000)
            }
        }
    }

    private func count(_ key: String, _ amount: Int) {
        report[key] = (report[key] as? Int ?? 0) + amount
    }

    /// The session for a source language: nil for the reader's own and for
    /// one this Mac can't do. A language other than the page's own is only
    /// used when it is already on the Mac: no download sheet for a quote.
    private func translator(for code: String) async throws -> (any TextTranslating)? {
        let language = Locale.Language(identifier: code)
        if TranslationLanguage.same(language, target) { return nil }
        if let known = sessions[code] { return known }
        let made = try? await session(from: language, main: false)
        sessions[code] = .some(made)
        return made
    }

    // MARK: - the translator

    private struct MarkerSession: TextTranslating {
        let tag: String

        func translate(_ strings: [String]) async throws -> [String] {
            strings.map { tag + $0 }
        }
    }

    /// A way to translate strings from one language into the target.
    /// macOS 26 opens a session with no view when the language is on the
    /// Mac already. Otherwise (macOS 15, or a language still to download)
    /// the session comes from SwiftUI's translationTask, in a 1×1 view in
    /// the tab's window, which is where the system's download sheet shows.
    private func session(from: Locale.Language, main: Bool) async throws -> (any TextTranslating)? {
        if engine == .markers {
            let tag = "[\(TranslationLanguage.code(from))→\(TranslationLanguage.code(target))] "
            return MarkerSession(tag: tag)
        }
        guard #available(macOS 15, *) else { throw Failure("Translate Page needs macOS 15 or later") }
        // SDK 26.4 and later default to Apple Intelligence's higher-fidelity
        // model. Keep page translation responsive as it was with older SDKs,
        // while retaining the newer model for pairs the fast one cannot do.
        #if compiler(>=6.3)
        var fast = false
        #else
        let fast = false
        #endif
        let status: LanguageAvailability.Status
        #if compiler(>=6.3)
        if #available(macOS 26.4, *) {
            let quick = await LanguageAvailability(preferredStrategy: .lowLatency).status(from: from, to: target)
            // A supported fast model may still need downloading even when
            // the same pair is already installed for high fidelity.
            if quick == .installed {
                fast = true
                status = quick
            } else {
                let high = await LanguageAvailability(preferredStrategy: .highFidelity).status(from: from, to: target)
                fast = quick != .unsupported && high != .installed
                status = fast ? quick : high
            }
        } else {
            status = await LanguageAvailability().status(from: from, to: target)
        }
        #else
        status = await LanguageAvailability().status(from: from, to: target)
        #endif
        try Task.checkCancellation()
        if main { report["availability"] = "\(status)" }
        switch status {
        case .unsupported:
            if main {
                throw Failure("\(TranslationLanguage.name(TranslationLanguage.code(from))) to \(TranslationLanguage.name(TranslationLanguage.code(target))) can't be translated on this Mac")
            }
            return nil
        case .installed:
            #if compiler(>=6.3)
            if #available(macOS 26.4, *) {
                let session = TranslationSession(installedSource: from, target: target,
                                                 preferredStrategy: fast ? .lowLatency : .highFidelity)
                return NativeSession(session)
            }
            #endif
            if #available(macOS 26, *) {
                let session = TranslationSession(installedSource: from, target: target)
                return NativeSession(session)
            }
        default:
            // To download: only for the page's own language, which you asked for.
            if !main { return nil }
        }
        guard let content = web?.window?.contentView else { throw Failure("Translate Page needs the tab in a window") }
        let lease = try await SessionLease.open(from: from, to: target, fast: fast, in: content)
        guard !Task.isCancelled else {
            lease.close()
            throw CancellationError()
        }
        leases.append(lease)
        return NativeSession(lease.session)
    }

    @available(macOS 15, *)
    @MainActor
    private final class NativeSession: TextTranslating {
        let session: TranslationSession

        init(_ session: TranslationSession) { self.session = session }

        func translate(_ strings: [String]) async throws -> [String] {
            let requests = strings.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
            var out = strings
            for response in try await session.translations(from: requests) {
                if let index = response.clientIdentifier.flatMap(Int.init), out.indices.contains(index) { out[index] = response.targetText }
            }
            return out
        }
    }

    /// What went wrong, said quietly in the sign's menu.
    private static func describe(_ error: Error, from: Locale.Language?, to: Locale.Language) -> String {
        let language = from.map { TranslationLanguage.name(TranslationLanguage.code($0)) } ?? "this page's language"
        if #available(macOS 15, *), let error = error as? TranslationError {
            switch error {
            case .unsupportedLanguagePairing, .unsupportedSourceLanguage, .unsupportedTargetLanguage:
                return "\(language) to \(TranslationLanguage.name(TranslationLanguage.code(to))) can't be translated on this Mac"
            case .unableToIdentifyLanguage:
                return "Search couldn't tell which language this page is in"
            default:
                break
            }
        }
        return "\(language) wasn't translated. The language may still need to be downloaded, in System Settings › General › Language & Region › Translation Languages"
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // MARK: - the page side

    static let restoreCall = "return window.__searchTr ? __searchTr.restore() : 0"

    /// The script each frame gets once, in Search's world. Only text node
    /// values and four attributes are ever written, and each original is
    /// kept beside it.
    static let script = #"""
    if (!window.__searchTr) (function () {
      // Left as they are, with everything in them.
      var SKIP = { script:1, style:1, noscript:1, textarea:1, input:1, select:1, option:1, code:1, pre:1,
                   kbd:1, samp:1, 'var':1, svg:1, math:1, canvas:1, template:1, iframe:1, frame:1,
                   object:1, embed:1, video:1, audio:1, head:1 };
      // Inline: a sentence goes on through them.
      var INLINE = { a:1, abbr:1, b:1, bdi:1, bdo:1, big:1, cite:1, data:1, del:1, dfn:1, em:1, font:1,
                     i:1, ins:1, label:1, mark:1, nobr:1, q:1, s:1, small:1, span:1, strike:1, strong:1,
                     sub:1, sup:1, time:1, tt:1, u:1, img:1, wbr:1, code:1, kbd:1, samp:1, 'var':1 };
      // Read as part of the sentence around them, never written.
      var FIXED = { code:1, kbd:1, samp:1, 'var':1 };
      var ATTRS = ['title', 'alt', 'placeholder', 'aria-label'];
      var LETTER = /\p{L}/u, SPACE = /\S/;
      var texts = new Map();      // text node -> { orig, ours, sent, kept }
      var attrs = new Map();      // element -> { name: the same }
      var units = [];             // id -> { targets }
      var watched = [], touched = [], whole = true;
      var applying = false, timer = 0;
      var run = null, out = null;

      function post(m) { try { webkit.messageHandlers.officeTranslate.postMessage(m); } catch (e) {} }
      function pending(rec, v) { return rec.ours !== v && rec.sent !== v && rec.kept !== v; }
      // A tab panel can be revealed without adding or editing any text.
      // aria-hidden alone also marks visible decorative text, so only defer
      // it on panels and menus that explicitly use that state.
      function deferred(el) {
        // A site's own style can show an element marked hidden: that one is read.
        return (el.hidden && getComputedStyle(el).display === 'none') || (el.getAttribute('aria-hidden') === 'true' &&
          el.matches('[role="tabpanel"],[role="menu"],[role="listbox"]'));
      }
      function closed(el) {
        if (el.getAttribute('translate') === 'no') return true;
        if (el.classList && el.classList.contains('notranslate')) return true;
        var c = el.getAttribute('contenteditable');
        return c !== null && c !== 'false';
      }
      function blockOf(n) {
        var el = n.parentNode;
        while (el && el.nodeType === 1 && INLINE[el.localName]) el = el.parentNode;
        return el;
      }
      function close() {
        if (run && run.targets.some(function (t) { return !t.fixed; })) {
          var id = units.length;
          units.push({ targets: run.targets });
          out.push({ id: id, parts: run.parts, gaps: run.gaps, fixed: run.targets.map(function (t) { return !!t.fixed; }), at: run.at });
        }
        run = null;
      }
      function part(text, target, at, block, lead) {
        if (run && (run.block !== block || run.parts.length >= 16 || run.chars + text.length > 1500)) close();
        if (!run) run = { block: block, parts: [], gaps: [], targets: [], chars: 0, space: false, at: at };
        run.gaps.push(run.parts.length > 0 && (run.space || lead));
        run.parts.push(text.trim());
        run.targets.push(target);
        run.chars += text.length;
        run.space = /\s$/.test(text);
      }
      function fixedPart(el) {
        var t = el.textContent;
        if (!SPACE.test(t)) { if (run) run.space = true; return; }
        part(t, { fixed: true }, el, blockOf(el), /^\s/.test(t));
      }
      function attributes(el) {
        var name = el.localName;
        for (var i = 0; i < ATTRS.length; i++) {
          var a = ATTRS[i];
          if (a === 'alt' && name !== 'img' && name !== 'area' && name !== 'input') continue;
          if (a === 'placeholder' && name !== 'input' && name !== 'textarea') continue;
          var v = el.getAttribute(a);
          if (!v || !LETTER.test(v)) continue;
          var map = attrs.get(el);
          if (!map) { map = {}; attrs.set(el, map); }
          var rec = map[a];
          if (rec && !pending(rec, v)) continue;
          if (!rec) { rec = map[a] = { orig: v }; } else if (rec.ours !== v) { rec.orig = v; rec.ours = null; }
          rec.kept = null; rec.sent = v;
          var id = units.length;
          units.push({ targets: [{ el: el, attr: a, rec: rec }] });
          out.push({ id: id, parts: [v.trim()], gaps: [false], fixed: [false], at: el });
        }
      }
      // An element as the walk meets it: what it says about the sentence
      // being read, and whether to go into it.
      function element(el) {
        var name = el.localName;
        if (name === 'br') { close(); return NodeFilter.FILTER_SKIP; }
        if (deferred(el)) { close(); return NodeFilter.FILTER_REJECT; }
        if (closed(el)) {
          if (INLINE[name]) fixedPart(el); else close();
          return NodeFilter.FILTER_REJECT;
        }
        if (el.hasAttribute('title') || el.hasAttribute('alt') || el.hasAttribute('placeholder') || el.hasAttribute('aria-label')) attributes(el);
        if (SKIP[name]) {
          if (FIXED[name]) fixedPart(el); else close();
          return NodeFilter.FILTER_REJECT;
        }
        if (el.shadowRoot) { close(); watch(el.shadowRoot); walk(el.shadowRoot); close(); }
        if (!INLINE[name]) close();
        return NodeFilter.FILTER_SKIP;
      }
      function text(n) {
        var v = n.nodeValue;
        if (!v || !SPACE.test(v)) { if (run) run.space = true; return; }
        var block = blockOf(n);
        if (!LETTER.test(v)) { part(v, { fixed: true }, n.parentNode, block, /^\s/.test(v)); return; }
        var rec = texts.get(n);
        if (rec && !pending(rec, v)) { close(); return; }
        if (!rec) { rec = { orig: v }; texts.set(n, rec); }
        else if (rec.ours !== v) { rec.orig = v; rec.ours = null; }
        rec.kept = null; rec.sent = v;
        part(v, { node: n, rec: rec }, n.parentNode, block, /^\s/.test(v));
      }
      function walk(root) {
        var doc = root.ownerDocument || root;
        var w = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
          acceptNode: function (n) { return n.nodeType === 1 ? element(n) : NodeFilter.FILTER_ACCEPT; }
        });
        for (var n = w.nextNode(); n; n = w.nextNode()) if (n.nodeType === 3) text(n);
        close();
      }
      // Whether something changed is somewhere the walk goes.
      function open(el) {
        for (var e = el; e; ) {
          if (e.nodeType === 11) { e = e.host; continue; }
          if (e.nodeType !== 1) { e = e.parentNode; continue; }
          if (SKIP[e.localName] || deferred(e) || closed(e)) return false;
          e = e.parentNode;
        }
        return true;
      }
      function top(el) {
        if (!el || !el.getBoundingClientRect) return 1e9;
        var r = el.getBoundingClientRect();
        if (r.width === 0 && r.height === 0) return 1e8;
        return r.bottom < 0 ? 1e7 - r.bottom : r.top;
      }
      function changed(node) {
        if (!whole) touched.push(node);
        if (touched.length > 200) { whole = true; touched = []; }
        if (!timer) timer = setTimeout(function () { timer = 0; post({ dirty: 1 }); }, 300);
      }
      var observer = new MutationObserver(function (records) {
        if (applying) return;
        for (var i = 0; i < records.length; i++) {
          var r = records[i], t = r.target;
          if (r.type === 'characterData') {
            var k = texts.get(t);
            if (k && (k.ours === t.nodeValue || k.sent === t.nodeValue)) continue;
            changed(t.parentNode);
          } else if (r.type === 'attributes') {
            if (r.attributeName === 'hidden' || r.attributeName === 'aria-hidden') {
              if (open(t)) changed(t);
              continue;
            }
            var m = attrs.get(t), rec = m && m[r.attributeName];
            if (rec && (rec.ours === t.getAttribute(r.attributeName) || rec.sent === t.getAttribute(r.attributeName))) continue;
            changed(t);
          } else {
            var real = false;
            for (var j = 0; j < r.addedNodes.length; j++) {
              var a = r.addedNodes[j];
              if (a.nodeType === 1 || (a.nodeType === 3 && LETTER.test(a.nodeValue))) { real = true; break; }
            }
            if (real) changed(t);
          }
        }
      });
      function watch(root) {
        if (watched.indexOf(root) >= 0) return;
        watched.push(root);
        observer.observe(root, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ATTRS.concat(['hidden', 'aria-hidden']) });
      }
      window.__searchTr = {
        // Every unit not yet sent: [id, parts, gaps, fixed], on screen first.
        collect: function () {
          if (document.designMode === 'on') return [];
          out = [];
          watch(document);
          var title = window === window.top && document.querySelector('title');
          if (title && title.firstChild && title.firstChild.nodeType === 3 && LETTER.test(title.textContent)) {
            text(title.firstChild); close();
          }
          var roots = whole ? [document.body || document.documentElement] : touched;
          whole = false; touched = [];
          var seen = [];
          for (var i = 0; i < roots.length; i++) {
            var root = roots[i];
            if (!root || !root.isConnected || seen.some(function (s) { return s.contains(root); })) continue;
            if (root.nodeType === 1 && root !== document.body && !open(root)) continue;
            seen.push(root);
            if (root.nodeType === 1 && root !== document.body && root !== document.documentElement) {
              if (element(root) !== NodeFilter.FILTER_SKIP) { close(); continue; }
            }
            walk(root);
          }
          if (texts.size > 20000) texts.forEach(function (rec, node) { if (!node.isConnected) texts.delete(node); });
          var list = out; out = null;
          var tops = list.map(function (u) { return top(u.at && u.at.nodeType === 1 ? u.at : u.at && u.at.parentElement); });
          var order = list.map(function (u, i) { return i; }).sort(function (a, b) { return tops[a] - tops[b] || a - b; });
          return order.map(function (i) { var u = list[i]; return [u.id, u.parts, u.gaps, u.fixed]; });
        },
        // [id, parts or null]: each part back in its own node; null keeps
        // the unit as it is (already in your language, or can't be done).
        apply: function (pairs) {
          applying = true;
          var n = 0;
          for (var i = 0; i < pairs.length; i++) {
            var u = units[pairs[i][0]], parts = pairs[i][1];
            if (!u) continue;
            units[pairs[i][0]] = null;
            for (var j = 0; j < u.targets.length; j++) {
              var t = u.targets[j];
              if (t.fixed) continue;
              var cur = t.node ? t.node.nodeValue : t.el.getAttribute(t.attr);
              if (cur !== t.rec.sent) continue;          // changed meanwhile: the next round has it
              t.rec.sent = null;
              var p = parts && parts[j];
              if (p == null || !SPACE.test(p)) { t.rec.kept = cur; continue; }
              var o = t.rec.orig, v = o.match(/^\s*/)[0] + p.trim() + o.match(/\s*$/)[0];
              t.rec.ours = v;
              if (t.node) t.node.nodeValue = v; else t.el.setAttribute(t.attr, v);
              n++;
            }
          }
          observer.takeRecords();
          applying = false;
          return n;
        },
        // Show Original: each value back exactly as it was, where the page
        // hasn't put something else there since.
        restore: function () {
          observer.disconnect();
          clearTimeout(timer);
          var n = 0;
          texts.forEach(function (rec, node) { if (rec.ours != null && node.nodeValue === rec.ours) { node.nodeValue = rec.orig; n++; } });
          attrs.forEach(function (map, el) {
            for (var a in map) { var rec = map[a]; if (rec.ours != null && el.getAttribute(a) === rec.ours) { el.setAttribute(a, rec.orig); n++; } }
          });
          delete window.__searchTr;
          return n;
        }
      };
    })();
    """#

    /// For every frame but the top, while the switch is on: "I'm here", so
    /// a frame of another site can be given the script too. Nothing else.
    static let announce = """
    if (window !== window.top) try { webkit.messageHandlers.officeTranslate.postMessage({ frame: 1 }); } catch (e) {}
    """
}

// MARK: - the session's view, before macOS 26 or for a download

@MainActor
private protocol Closable: AnyObject { func close() }

/// A 1×1 clear view in the tab's window whose translationTask hands out a
/// session, and holds it open until closed.
@available(macOS 15, *)
@MainActor
private final class SessionLease: Closable {
    private(set) var session: TranslationSession!
    private var host: NSView?
    private var hold: CheckedContinuation<Void, Never>?
    private var closed = false

    static func open(from: Locale.Language, to: Locale.Language, fast: Bool, in content: NSView) async throws -> SessionLease {
        let lease = SessionLease()
        let configuration: TranslationSession.Configuration
        #if compiler(>=6.3)
        if #available(macOS 26.4, *) {
            configuration = .init(source: from, target: to, preferredStrategy: fast ? .lowLatency : .highFidelity)
        } else {
            configuration = .init(source: from, target: to)
        }
        #else
        configuration = .init(source: from, target: to)
        #endif
        let session: TranslationSession = await withCheckedContinuation { got in
            var given = false
            let view = NSHostingView(rootView: SessionHost(configuration: configuration) { session in
                guard !given else { return }
                given = true
                got.resume(returning: session)
                await withCheckedContinuation { (hold: CheckedContinuation<Void, Never>) in
                    if lease.closed { hold.resume() } else { lease.hold = hold }
                }
            })
            view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            view.alphaValue = 0.01
            content.addSubview(view)
            lease.host = view
        }
        lease.session = session
        return lease
    }

    func close() {
        closed = true
        hold?.resume()
        hold = nil
        host?.removeFromSuperview()
        host = nil
    }
}

@available(macOS 15, *)
private struct SessionHost: View {
    let configuration: TranslationSession.Configuration
    let work: (TranslationSession) async -> Void

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .translationTask(configuration) { session in await work(session) }
    }
}

// MARK: - the frames and the page's changes

/// Frames saying they're there, and pages saying their words changed.
final class TranslateRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeTranslate"
    weak var tab: Tab?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let said = message.body as? [String: Any] else { return }
        let frame = message.frameInfo
        MainActor.assumeIsolated {
            guard let tab, let web = tab.built, web === message.webView else { return }
            if said["frame"] != nil, !frame.isMainFrame {
                tab.translateFrames.append(frame)
                if tab.translateFrames.count > 64 { tab.translateFrames.removeFirst() }
                tab.translator?.arrived(frame)
            } else if said["dirty"] != nil {
                tab.translator?.changed(in: frame.isMainFrame ? nil : frame)
            }
        }
    }
}

// MARK: - the tab

extension Tab {
    /// Translate Page, or Show Original, as the page's menu and the sign do.
    func toggleTranslation() {
        if let translator, translation?.failed != true {
            translator.end(restore: true)
        } else {
            PageTranslator.start(self)
        }
    }

    /// The page went: nothing to put back. A tab going to sleep translated
    /// is translated again when it wakes on the same page.
    func translationGone(sleeping: Bool) {
        if sleeping, let translator, let url = pageAddress {
            translateOnWake = (url, TranslationLanguage.code(translator.target))
        }
        translator?.end(restore: false)
        translation = nil
        translateFrames = []
    }

    func failTranslation(_ mark: TranslationMark) {
        translation = mark
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.translation == mark { self?.translation = nil }
        }
    }

    /// Whether the page's language is one translated as it opens: always
    /// (Settings), or in this private tab only.
    func alwaysTranslates(_ code: String) -> Bool {
        if shy && translateLanguages.contains(code) { return true }
        return services.prefs.automaticTranslation && services.prefs.translateAlways.contains(code)
    }

    /// Always Translate <language>, on or off. A private tab keeps it to
    /// itself, written nowhere.
    func setAlwaysTranslates(_ code: String, _ on: Bool) {
        if shy {
            if on { translateLanguages.insert(code) } else { translateLanguages.remove(code) }
        } else {
            if on {
                services.prefs.translateAlways.insert(code)
                services.prefs.automaticTranslation = true
            } else {
                services.prefs.translateAlways.remove(code)
            }
        }
    }

    /// A page has come in: translated if it's in a language you always
    /// translate, or if it's the one this tab had translated as it slept.
    func translateIfWanted() {
        guard PageTranslator.enabled, translator == nil, let web = built, let url = pageAddress,
              ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return }
        if let wake = translateOnWake {
            translateOnWake = nil
            if wake.url == url {
                PageTranslator.start(self, to: Locale.Language(identifier: wake.to))
                return
            }
        }
        guard (services.prefs.automaticTranslation && !services.prefs.translateAlways.isEmpty)
                || (shy && !translateLanguages.isEmpty) else { return }
        Task { @MainActor [weak self, weak web] in
            guard let web,
                  let pair = try? await web.callAsyncJavaScript(
                    "return [document.documentElement.lang || '', document.body ? document.body.innerText.slice(0, 3000) : '']",
                    contentWorld: Web.world) as? [String],
                  pair.count == 2, self?.translator == nil, self?.built === web, self?.pageAddress == url else { return }
            let language = await TranslationLanguage.sample(pair[1], hint: pair[0])
            guard let self, self.translator == nil, self.built === web, self.pageAddress == url,
                  let language, !TranslationLanguage.same(language, TranslationLanguage.preferredTarget(self.services.prefs.translateTarget)),
                  self.alwaysTranslates(TranslationLanguage.code(language)) else { return }
            PageTranslator.start(self)
        }
    }
}

// MARK: - the sign and its menu

/// The sign beside a tab's title while its page is translated: the size
/// of the other marks there, and gone with the page or Show Original.
struct TranslateSign: View {
    @ObservedObject var tab: Tab
    var colour: Color = Palette.muted
    /// Drawn open, for a picture of it (tests).
    var shown = false

    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        if let mark = tab.translation {
            let lit = hovering || showing || shown
            Button { showing.toggle() } label: {
                Image(systemName: mark.failed ? "exclamationmark.bubble" : "translate")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(lit ? Palette.ink : colour.opacity(mark.phase == .working ? 0.4 : 0.75))
                    .frame(width: 17, height: 15)
                    .background(Palette.ink.opacity(lit ? 0.07 : 0),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(TranslateMenu.heading(mark))
            .accessibilityLabel(TranslateMenu.heading(mark))
            .popover(isPresented: $showing, hangingFrom: .bottom) {
                TranslateMenu(tab: tab, prefs: tab.services.prefs, showing: $showing)
            }
            .animation(tab.services.prefs.motion.quick, value: hovering)
            .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }
}

/// What the sign offers: Show Original, and Always Translate the page's
/// language (in a private tab, for that tab only).
struct TranslateMenu: View {
    @ObservedObject var tab: Tab
    @ObservedObject var prefs: Preferences
    @Binding var showing: Bool

    static func heading(_ mark: TranslationMark) -> String {
        let from = mark.from.map(TranslationLanguage.name)
        switch mark.phase {
        case .working: return from.map { "Translating from \($0)…" } ?? "Translating…"
        case .done: return from.map { "Translated from \($0)" } ?? "Translated"
        case .failed(let message): return message
        }
    }

    var body: some View {
        let mark = tab.translation ?? TranslationMark(from: nil, to: "en", phase: .done)
        VStack(alignment: .leading, spacing: 0) {
            Text(TranslateMenu.heading(mark))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 11)
                .padding(.bottom, mark.failed ? 11 : 3)
            if !mark.failed {
                VStack(spacing: 1) {
                    Item(symbol: "arrow.uturn.backward", title: "Show Original") {
                        tab.translator?.end(restore: true)
                        showing = false
                    }
                    if let from = mark.from {
                        let on = tab.alwaysTranslates(from)
                        Item(symbol: on ? "checkmark" : "circle.dashed",
                             title: tab.shy ? "Translate \(TranslationLanguage.name(from)) in This Tab" : "Always Translate \(TranslationLanguage.name(from))") {
                            tab.setAlwaysTranslates(from, !on)
                        }
                        .help(tab.shy ? "Only until this private tab closes" : "Settings › Browsing › Pages lists the languages always translated")
                    }
                }
                .padding(6)
                Divider().overlay(Palette.hairline)
                Text("Translated on this Mac. Nothing is sent anywhere.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.faint)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 270, alignment: .leading)
        .popoverGround()
    }

    private struct Item: View {
        let symbol: String
        let title: String
        let act: () -> Void
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Palette.muted).frame(width: 14)
                Text(title).font(.system(size: 12.5)).foregroundStyle(Palette.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.wash : .clear))
            .contentShape(Rectangle())
            .onTapGesture(perform: act)
            .onHover { hovering = $0 }
        }
    }
}

/// Use the same language identifiers as detection and the tab menu.
struct AutomaticTranslationControl: View {
    @ObservedObject var prefs: Preferences
    @State private var languages: [String] = []

    var body: some View {
        HStack(spacing: 10) {
            if prefs.automaticTranslation {
                Menu {
                    ForEach(languages, id: \.self) { code in
                        Toggle(TranslationLanguage.name(code), isOn: Binding(
                            get: { prefs.translateAlways.contains(code) },
                            set: { on in
                                if on { prefs.translateAlways.insert(code) }
                                else { prefs.translateAlways.remove(code) }
                            }
                        ))
                    }
                } label: {
                    Text(prefs.translateAlways.isEmpty ? "Choose Languages…" : "Languages (\(prefs.translateAlways.count))")
                }
                .fixedSize()
                .disabled(languages.isEmpty)
                .task { languages = await PageTranslator.supportedCodes() }
            }
            Switch(on: $prefs.automaticTranslation)
        }
    }
}

/// Settings › Browsing › Pages, under the automatic translation switch.
struct TranslateLanguageList: View {
    @ObservedObject var prefs: Preferences

    var body: some View {
        ForEach(prefs.translateAlways.sorted(), id: \.self) { code in
            Rule()
            Line("Always translate \(TranslationLanguage.name(code))", "Pages in \(TranslationLanguage.name(code)) are translated as they open") {
                Pill("Remove") { prefs.translateAlways.remove(code) }
            }
        }
    }
}

/// Load Apple's current language list only when this settings control appears.
struct TranslateTargetPicker: View {
    @ObservedObject var prefs: Preferences
    @State private var languages: [String] = []

    var body: some View {
        Picker("Translation language", selection: $prefs.translateTarget) {
            Text("System Default").tag("")
            if !prefs.translateTarget.isEmpty && !languages.contains(prefs.translateTarget) {
                Text(TranslationLanguage.name(prefs.translateTarget)).tag(prefs.translateTarget)
            }
            ForEach(languages, id: \.self) { code in
                Text(TranslationLanguage.name(code)).tag(code)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .task { languages = await PageTranslator.supportedCodes() }
    }
}
