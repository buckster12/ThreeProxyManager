@testable import ThreeProxyManager

/// Профиль с двумя слушателями.
///
/// `ProxyProfile.starter()` теперь отдаёт ровно один сервис: второй никогда не получал
/// апстрим и потому рендерился как `deny *` — прокси, который выглядит настроенным и
/// отказывает во всём. Поведение с несколькими сервисами при этом никуда не делось и
/// проверяться должно, просто перестало быть значением по умолчанию.
func twoServiceProfile() -> ProxyProfile {
    var profile = ProxyProfile.starter()
    var socks = ProxyService.makeDefault(kind: .socks)
    socks.name = "SOCKS5 1080"
    socks.authMethods = [.iponly]
    socks.rules = [AccessRule(action: .allow, sources: "127.0.0.1")]
    profile.services.append(socks)
    return profile
}
