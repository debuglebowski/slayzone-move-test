// kc <create|read|grant|recreate|acl> <service> [appPath...]
// Keychain probe: items made the way Electron safeStorage makes them (legacy API, default access).
import Foundation
import Security

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage"); exit(2) }
let cmd = args[1], service = args[2], account = "kc"
let paths = Array(args.dropFirst(3))
func out(_ s: String) { print("[\(cmd) \(service)] \(s)"); fflush(stdout) }
func msg(_ st: OSStatus) -> String { "\(st) \(SecCopyErrorMessageString(st, nil) as String? ?? "")" }

func findItem(withPassword: Bool) -> (OSStatus, SecKeychainItem?, Data?) {
  var item: SecKeychainItem?
  var len: UInt32 = 0
  var data: UnsafeMutableRawPointer?
  let st = withPassword
    ? SecKeychainFindGenericPassword(nil, UInt32(service.utf8.count), service, UInt32(account.utf8.count), account, &len, &data, &item)
    : SecKeychainFindGenericPassword(nil, UInt32(service.utf8.count), service, UInt32(account.utf8.count), account, nil, nil, &item)
  var pw: Data?
  if let data { pw = Data(bytes: data, count: Int(len)); SecKeychainItemFreeContent(nil, data) }
  return (st, item, pw)
}
func trusted(_ path: String?) -> SecTrustedApplication? {
  var app: SecTrustedApplication?
  let st = SecTrustedApplicationCreateFromPath(path, &app)
  if st != errSecSuccess { out("trustedApp \(path ?? "self") failed: \(msg(st))") }
  return app
}

switch cmd {
case "create":
  let pw = "secret-\(UUID().uuidString)"
  let st = SecKeychainAddGenericPassword(nil, UInt32(service.utf8.count), service, UInt32(account.utf8.count), account, UInt32(pw.utf8.count), pw, nil)
  out("status \(msg(st))")
case "read":
  let (st, _, pw) = findItem(withPassword: true)
  out("status \(msg(st)) bytes=\(pw?.count ?? -1)")
case "grant":
  let (st, item, _) = findItem(withPassword: false)
  guard st == errSecSuccess, let item else { out("find \(msg(st))"); exit(1) }
  var access: SecAccess?
  var s = SecKeychainItemCopyAccess(item, &access); out("copyAccess \(msg(s))")
  guard let access else { exit(1) }
  var list: CFArray?
  s = SecAccessCopyACLList(access, &list)
  let acls = (list as? [SecACL]) ?? []
  let add = paths.compactMap { trusted($0) }
  var changed = 0
  for acl in acls {
    let auths = SecACLCopyAuthorizations(acl) as? [String] ?? []
    guard auths.contains(kSecACLAuthorizationDecrypt as String) else { continue }
    var apps: CFArray?; var desc: CFString?; var prompt = SecKeychainPromptSelector()
    SecACLCopyContents(acl, &apps, &desc, &prompt)
    guard let cur = apps as? [SecTrustedApplication] else { out("acl already open to any app"); continue }
    s = SecACLSetContents(acl, (cur + add) as CFArray, desc ?? "" as CFString, prompt)
    out("setContents \(msg(s))"); changed += 1
  }
  s = SecKeychainItemSetAccess(item, access)
  out("setAccess \(msg(s)) (acls changed: \(changed))")
case "recreate":
  let (st, item, pw) = findItem(withPassword: true)
  guard st == errSecSuccess, let item, let pw else { out("read \(msg(st))"); exit(1) }
  var s = SecKeychainItemDelete(item); out("delete \(msg(s))")
  let apps = ([trusted(nil)] + paths.map { trusted($0) }).compactMap { $0 }
  var access: SecAccess?
  s = SecAccessCreate(service as CFString, apps as CFArray, &access); out("accessCreate \(msg(s))")
  // Create WITH the access list in one call (no later ACL change).
  var svc = Array(service.utf8), acc = Array(account.utf8)
  s = svc.withUnsafeMutableBytes { sp in acc.withUnsafeMutableBytes { ap in
    var attrs = [
      SecKeychainAttribute(tag: SecItemAttr.serviceItemAttr.rawValue, length: UInt32(sp.count), data: sp.baseAddress),
      SecKeychainAttribute(tag: SecItemAttr.accountItemAttr.rawValue, length: UInt32(ap.count), data: ap.baseAddress),
    ]
    return attrs.withUnsafeMutableBufferPointer { ab in
      var list = SecKeychainAttributeList(count: 2, attr: ab.baseAddress)
      return pw.withUnsafeBytes { p in
        SecKeychainItemCreateFromContent(SecItemClass.genericPasswordItemClass, &list, UInt32(pw.count), p.baseAddress, nil, access, nil)
      }
    }
  } }
  out("createWithAccess \(msg(s))")
case "acl":
  let (st, item, _) = findItem(withPassword: false)
  guard st == errSecSuccess, let item else { out("find \(msg(st))"); exit(1) }
  var access: SecAccess?; SecKeychainItemCopyAccess(item, &access)
  var list: CFArray?; if let access { SecAccessCopyACLList(access, &list) }
  for acl in (list as? [SecACL]) ?? [] {
    var apps: CFArray?; var desc: CFString?; var prompt = SecKeychainPromptSelector()
    SecACLCopyContents(acl, &apps, &desc, &prompt)
    let auths = (SecACLCopyAuthorizations(acl) as? [String] ?? []).joined(separator: ",")
    let names = (apps as? [SecTrustedApplication])?.map { app -> String in
      var d: CFData?; SecTrustedApplicationCopyData(app, &d)
      return String(data: (d as Data?) ?? Data(), encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? "?"
    } ?? ["<any app>"]
    out("acl [\(auths)] apps=\(names) desc=\(desc ?? "" as CFString)")
  }
default: print("unknown"); exit(2)
}
