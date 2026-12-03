import AppKit

// EncryptboardApplication drops synthetic keyboard and mouse input (see InputGuard).
#if EB_QA
// build.sh refuses to ship a binary containing this line.
NSLog("EB_QA build: fake-input filter, capture exclusion and keychain are off")
#endif
let app = EncryptboardApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
