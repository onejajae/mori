import AppKit

MainActor.assumeIsolated {
    let checks = Checks()
    let suite = CommandLine.arguments.dropFirst().first ?? "all"
    if suite == "logic" || suite == "all" { checks.logic() }
    if suite == "live" || suite == "render" || suite == "all" {
        NSApplication.shared.setActivationPolicy(.prohibited)
        if suite != "render" { checks.live() }
        if suite != "live" { checks.render() }
    }
    guard ["all", "logic", "live", "render"].contains(suite) else { exit(2) }
    checks.finish(suite)
}
