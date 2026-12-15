import UIKit
import WebKit
import ReplayKit

/// The iPad side: a browser and a notes panel that the iPhone drives with a pointer, keys and text,
/// plus the button that starts mirroring the whole iPad screen to the iPhone.
/// (iPadOS lets an app move a pointer and type only inside itself, so the phone controls what's in Strip.)
final class HostViewController: UIViewController, UITextFieldDelegate, UITextViewDelegate, WKNavigationDelegate {
    private let dialer = PhoneDialer(role: "control", deviceName: UIDevice.current.name, queue: DispatchQueue(label: "strip.host"))
    private let web: WKWebView = {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        return WKWebView(frame: .zero, configuration: config)
    }()
    private let urlField = UITextField()
    private let notes = UITextView()
    private let notesPanel = UIView()
    private let statusLabel = UILabel()
    private let statusDot = UIView()
    private let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
    private let cursor = UIView()
    private var cursorPoint = CGPoint.zero
    private var cursorHide: DispatchWorkItem?
    private var saveNotes: DispatchWorkItem?
    private var lastState: HostState?
    private var timer: Timer?
    private static let home = URL(string: "https://www.google.com")!

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = .stripPaper
        buildUI()

        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: Self.home))
        notes.text = UserDefaults.standard.string(forKey: "notes") ?? ""
        UIDevice.current.isBatteryMonitoringEnabled = true

        dialer.onReady = { [weak self] name in DispatchQueue.main.async { self?.setStatus(connected: true, name: name) } }
        dialer.onClosed = { [weak self] in DispatchQueue.main.async { self?.setStatus(connected: false, name: "") } }
        dialer.onMessage = { [weak self] m in DispatchQueue.main.async { self?.handle(m) } }
        dialer.start()
        setStatus(connected: false, name: "")

        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.publish(force: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if cursorPoint == .zero { cursorPoint = CGPoint(x: view.bounds.midX, y: view.bounds.midY) }
    }

    // MARK: layout

    private func buildUI() {
        let wordmark = UILabel()
        let text = NSMutableAttributedString(string: "strip", attributes: [.font: UIFont.rounded(26, .heavy), .foregroundColor: UIColor.stripInk])
        text.append(NSAttributedString(string: ".", attributes: [.font: UIFont.rounded(26, .heavy), .foregroundColor: UIColor.stripSignal]))
        wordmark.attributedText = text

        urlField.placeholder = "חיפוש או כתובת"
        urlField.font = .rounded(16, .medium)
        urlField.backgroundColor = .white
        urlField.layer.cornerRadius = 22
        urlField.keyboardType = .webSearch
        urlField.returnKeyType = .go
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.clearButtonMode = .whileEditing
        urlField.textAlignment = .left
        urlField.semanticContentAttribute = .forceLeftToRight
        urlField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1))
        urlField.leftViewMode = .always
        urlField.delegate = self
        urlField.heightAnchor.constraint(equalToConstant: 44).isActive = true

        picker.preferredExtension = (Bundle.main.bundleIdentifier ?? "") + ".broadcast"
        picker.showsMicrophoneButton = false
        for case let button as UIButton in picker.subviews { button.tintColor = .white }
        let mirrorPill = pill(color: .stripSignal)
        let mirrorLabel = UILabel()
        mirrorLabel.text = "שיקוף לאייפון"
        mirrorLabel.font = .rounded(14, .bold)
        mirrorLabel.textColor = .white
        let mirrorStack = UIStackView(arrangedSubviews: [picker, mirrorLabel])
        mirrorStack.spacing = 2
        mirrorStack.alignment = .center
        embed(mirrorStack, in: mirrorPill, insets: UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 14))
        picker.widthAnchor.constraint(equalToConstant: 40).isActive = true
        picker.heightAnchor.constraint(equalToConstant: 40).isActive = true

        statusDot.layer.cornerRadius = 4
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        statusLabel.font = .rounded(13)
        statusLabel.textColor = .stripInk
        let statusPill = pill(color: .white)
        let statusStack = UIStackView(arrangedSubviews: [statusDot, statusLabel])
        statusStack.spacing = 7
        statusStack.alignment = .center
        embed(statusStack, in: statusPill, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))

        let bar = UIStackView(arrangedSubviews: [
            wordmark,
            iconButton("chevron.backward") { [weak self] in self?.web.goBack() },
            iconButton("chevron.forward") { [weak self] in self?.web.goForward() },
            iconButton("arrow.clockwise") { [weak self] in self?.web.reload() },
            iconButton("house") { [weak self] in self?.web.load(URLRequest(url: HostViewController.home)) },
            urlField,
            iconButton("note.text") { [weak self] in self?.toggleNotes() },
            mirrorPill,
            statusPill,
        ])
        bar.spacing = 8
        bar.alignment = .center
        bar.setCustomSpacing(18, after: wordmark)

        notesPanel.backgroundColor = .white
        notesPanel.layer.cornerRadius = 24
        notes.font = .rounded(17, .medium)
        notes.textColor = .stripInk
        notes.backgroundColor = .clear
        notes.delegate = self
        let notesTitle = UILabel()
        notesTitle.text = "פתקים"
        notesTitle.font = .rounded(13, .bold)
        notesTitle.textColor = UIColor.stripInk.withAlphaComponent(0.5)
        let notesStack = UIStackView(arrangedSubviews: [notesTitle, notes])
        notesStack.axis = .vertical
        notesStack.spacing = 6
        embed(notesStack, in: notesPanel, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        notesPanel.widthAnchor.constraint(equalToConstant: 320).isActive = true
        notesPanel.isHidden = !UserDefaults.standard.bool(forKey: "notesOpen")

        web.layer.cornerRadius = 24
        web.clipsToBounds = true
        let content = UIStackView(arrangedSubviews: [web, notesPanel])
        content.spacing = 12

        [bar, content].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
        ])

        cursor.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
        cursor.layer.cornerRadius = 14
        cursor.backgroundColor = UIColor.stripSignal.withAlphaComponent(0.85)
        cursor.layer.borderColor = UIColor.white.cgColor
        cursor.layer.borderWidth = 3
        cursor.layer.shadowColor = UIColor.black.cgColor
        cursor.layer.shadowOpacity = 0.3
        cursor.layer.shadowRadius = 6
        cursor.layer.shadowOffset = CGSize(width: 0, height: 2)
        cursor.isUserInteractionEnabled = false
        cursor.alpha = 0
        view.addSubview(cursor)
    }

    private func iconButton(_ symbol: String, _ action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        config.baseBackgroundColor = .white
        config.baseForegroundColor = .stripInk
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    private func pill(color: UIColor) -> UIView {
        let v = UIView()
        v.backgroundColor = color
        v.layer.cornerRadius = 22
        v.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return v
    }

    private func embed(_ child: UIView, in parent: UIView, insets: UIEdgeInsets) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(greaterThanOrEqualTo: parent.topAnchor, constant: insets.top),
            child.bottomAnchor.constraint(lessThanOrEqualTo: parent.bottomAnchor, constant: -insets.bottom),
            child.centerYAnchor.constraint(equalTo: parent.centerYAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
        ])
    }

    private func setStatus(connected: Bool, name: String) {
        statusDot.backgroundColor = connected ? .stripGo : UIColor.stripInk.withAlphaComponent(0.2)
        statusLabel.text = connected ? name : "מחפש אייפון…"
        if connected { publish(force: true) }
    }

    private func toggleNotes() {
        UIView.animate(withDuration: 0.25) {
            self.notesPanel.isHidden.toggle()
            self.view.layoutIfNeeded()
        }
        UserDefaults.standard.set(!notesPanel.isHidden, forKey: "notesOpen")
    }

    // MARK: messages from the phone

    private func handle(_ m: Msg) {
        switch m.t {
        case "move": moveCursor(m.dx ?? 0, m.dy ?? 0)
        case "click": click(at: cursorPoint)
        case "scroll": scroll(m.dx ?? 0, m.dy ?? 0)
        case "tapAt": if let x = m.x, let y = m.y { tapAt(x, y) }
        case "key": if let k = m.k { key(k) }
        case "type": typeText(m.text ?? "")
        case "open": if let t = m.text { open(t) }
        case "notes":
            if let t = m.text, t != notes.text {
                notes.text = t
                notesChanged(publishNow: false)
            }
        default: break
        }
    }

    private func moveCursor(_ dx: Double, _ dy: Double) {
        cursorPoint.x = min(max(0, cursorPoint.x + CGFloat(dx)), view.bounds.width - 1)
        cursorPoint.y = min(max(0, cursorPoint.y + CGFloat(dy)), view.bounds.height - 1)
        showCursor()
    }

    private func showCursor() {
        cursor.center = cursorPoint
        view.bringSubviewToFront(cursor)
        cursor.alpha = 1
        cursorHide?.cancel()
        let work = DispatchWorkItem { [weak self] in UIView.animate(withDuration: 0.4) { self?.cursor.alpha = 0 } }
        cursorHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func pulseCursor() {
        showCursor()
        UIView.animate(withDuration: 0.08, animations: { self.cursor.transform = CGAffineTransform(scaleX: 0.7, y: 0.7) }) { _ in
            UIView.animate(withDuration: 0.12) { self.cursor.transform = .identity }
        }
    }

    /// A tap on the phone's mirrored picture: x, y are 0…1 across the whole iPad screen.
    private func tapAt(_ x: Double, _ y: Double) {
        guard let window = view.window else { return }
        let inWindow = CGPoint(x: x * window.bounds.width, y: y * window.bounds.height)
        cursorPoint = view.convert(inWindow, from: window)
        click(at: cursorPoint)
    }

    private func click(at point: CGPoint) {
        pulseCursor()
        guard let hit = view.hitTest(point, with: nil) else { return }
        if hit.isDescendant(of: web) {
            view.endEditing(true)
            let p = view.convert(point, to: web)
            js("""
               const e = document.elementFromPoint(x, y);
               if (!e) return;
               const o = { bubbles: true, cancelable: true, clientX: x, clientY: y, view: window };
               for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup']) {
                 try { e.dispatchEvent(t.startsWith('pointer') && window.PointerEvent ? new PointerEvent(t, o) : new MouseEvent(t, o)); } catch (_) {}
               }
               const field = e.closest('input, textarea, select, [contenteditable]');
               if (field) field.focus();
               e.click();
               """, ["x": p.x / web.pageZoom, "y": p.y / web.pageZoom])
            return
        }
        var v: UIView? = hit
        while let current = v {
            if let field = current as? UITextField {
                field.becomeFirstResponder()
                return
            }
            if let textView = current as? UITextView {
                textView.becomeFirstResponder()
                if let pos = textView.closestPosition(to: view.convert(point, to: textView)) {
                    textView.selectedTextRange = textView.textRange(from: pos, to: pos)
                }
                return
            }
            if let control = current as? UIControl, control.isEnabled {
                control.sendActions(for: .touchUpInside)
                control.sendActions(for: .primaryActionTriggered)
                return
            }
            v = current.superview
        }
    }

    private func scroll(_ dx: Double, _ dy: Double) {
        if notes.isFirstResponder || notesPanel.frame.contains(view.convert(cursorPoint, to: notesPanel.superview)) && !notesPanel.isHidden {
            let maxY = max(0, notes.contentSize.height - notes.bounds.height)
            notes.contentOffset.y = min(max(0, notes.contentOffset.y + CGFloat(dy)), maxY)
            return
        }
        let p = view.convert(cursorPoint, to: web)
        js("""
           let e = document.elementFromPoint(x, y);
           while (e && e !== document.body && e !== document.documentElement) {
             const s = getComputedStyle(e);
             if (/(auto|scroll)/.test(s.overflowY + s.overflowX) && (e.scrollHeight > e.clientHeight || e.scrollWidth > e.clientWidth)) { e.scrollBy(dx, dy); return; }
             e = e.parentElement;
           }
           window.scrollBy(dx, dy);
           """, ["x": p.x / web.pageZoom, "y": p.y / web.pageZoom, "dx": dx, "dy": dy])
    }

    /// The UIKit field that has the keyboard focus, if any (otherwise text goes to the web page).
    private var nativeField: (UIResponder & UIKeyInput)? {
        if urlField.isFirstResponder { return urlField }
        if notes.isFirstResponder { return notes }
        return nil
    }

    private func typeText(_ text: String) {
        guard !text.isEmpty else { return }
        if let field = nativeField {
            field.insertText(text)
            if field === notes { notesChanged(publishNow: true) }
            return
        }
        js("""
           const a = document.activeElement;
           if (!a || a === document.body) return 'nofocus';
           if (document.execCommand('insertText', false, t)) return 'ok';
           if ('value' in a) { a.value += t; a.dispatchEvent(new Event('input', { bubbles: true })); return 'ok'; }
           return 'nofocus';
           """, ["t": text]) { [weak self] result in
            if (result as? String) == "nofocus" { self?.toastPhone("קודם בחר שדה באייפד: הקשה עליו במשטח") }
        }
    }

    private func key(_ k: String) {
        switch k {
        case "back": web.goBack()
        case "forward": web.goForward()
        case "reload": web.reload()
        case "home": web.load(URLRequest(url: Self.home))
        case "top": js("window.scrollTo({ top: 0, behavior: 'smooth' });")
        case "pgup": js("window.scrollBy({ top: -innerHeight * 0.85, behavior: 'smooth' });")
        case "pgdn": js("window.scrollBy({ top: innerHeight * 0.85, behavior: 'smooth' });")
        case "zoomIn": web.pageZoom = min(3, web.pageZoom + 0.1)
        case "zoomOut": web.pageZoom = max(0.5, web.pageZoom - 0.1)
        case "address":
            urlField.becomeFirstResponder()
            urlField.selectAll(nil)
        case "notes": toggleNotes()
        case "center":
            cursorPoint = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            showCursor()
        case "mirror":
            for case let button as UIButton in picker.subviews { button.sendActions(for: .touchUpInside) }
        case "esc":
            view.endEditing(true)
            js("document.activeElement && document.activeElement.blur();")
        case "backspace":
            if let field = nativeField {
                field.deleteBackward()
                if field === notes { notesChanged(publishNow: true) }
            } else {
                js("document.execCommand('delete');")
            }
        case "enter":
            if urlField.isFirstResponder {
                open(urlField.text ?? "")
            } else if notes.isFirstResponder {
                notes.insertText("\n")
                notesChanged(publishNow: true)
            } else {
                js("""
                   const a = document.activeElement;
                   if (!a) return;
                   const o = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
                   const go = a.dispatchEvent(new KeyboardEvent('keydown', o));
                   a.dispatchEvent(new KeyboardEvent('keyup', o));
                   if (!go) return;
                   if (a.tagName === 'TEXTAREA' || a.isContentEditable) document.execCommand('insertLineBreak');
                   else if (a.form) a.form.requestSubmit ? a.form.requestSubmit() : a.form.submit();
                   else if (a.click && a.tagName !== 'INPUT') a.click();
                   """)
            }
        case "tab":
            if nativeField != nil { view.endEditing(true) }
            js("""
               const all = [...document.querySelectorAll('a[href], button, input, select, textarea, [tabindex]:not([tabindex="-1"])')]
                 .filter(e => !e.disabled && e.offsetParent !== null);
               const next = all[(all.indexOf(document.activeElement) + 1) % all.length];
               if (next) { next.focus(); next.scrollIntoView({ block: 'center' }); }
               """)
        default: break
        }
        publish(force: false)
    }

    private func open(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var url: URL?
        if t.contains(" ") || !t.contains(".") {
            var c = URLComponents(string: "https://www.google.com/search")!
            c.queryItems = [URLQueryItem(name: "q", value: t)]
            url = c.url
        } else {
            url = URL(string: t.lowercased().hasPrefix("http") ? t : "https://" + t)
        }
        if let url { web.load(URLRequest(url: url)) }
        urlField.resignFirstResponder()
    }

    private func js(_ body: String, _ args: [String: Any] = [:], done: ((Any?) -> Void)? = nil) {
        web.callAsyncJavaScript(body, arguments: args, in: nil, in: .page) { result in
            switch result {
            case .success(let value): done?(value)
            case .failure: done?(nil)
            }
        }
    }

    private func toastPhone(_ text: String) {
        var m = Msg("toast")
        m.text = text
        dialer.send(m)
    }

    // MARK: state for the phone's second screen

    private func publish(force: Bool) {
        let level = UIDevice.current.batteryLevel
        let state = HostState(title: web.title ?? "", url: web.url?.absoluteString ?? "", canBack: web.canGoBack,
                              canForward: web.canGoForward, battery: level < 0 ? -1 : Int(level * 100), notes: notes.text)
        guard force || state != lastState else { return }
        lastState = state
        var m = Msg("state")
        m.state = state
        dialer.send(m)
    }

    private func notesChanged(publishNow: Bool) {
        saveNotes?.cancel()
        let text = notes.text ?? ""
        let work = DispatchWorkItem { UserDefaults.standard.set(text, forKey: "notes") }
        saveNotes = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        if publishNow { publish(force: false) } else { lastState?.notes = text }
    }

    func textViewDidChange(_ textView: UITextView) { notesChanged(publishNow: true) }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        open(textField.text ?? "")
        return false
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if !urlField.isFirstResponder { urlField.text = webView.url?.absoluteString }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !urlField.isFirstResponder { urlField.text = webView.url?.absoluteString }
        publish(force: false)
    }
}
