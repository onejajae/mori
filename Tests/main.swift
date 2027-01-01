import AppKit

let checks = Checks()
let suite = CommandLine.arguments.dropFirst().first ?? "all"
if suite == "logic" || suite == "all" {
    checks.logic()
    #if SMC_TESTS
    checks.smc()
    #endif
}
if suite == "live" || suite == "render" || suite == "all" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    if suite != "render" { checks.live() }
    if suite != "live" { checks.render() }
}
if suite == "fan" || suite == "all" {
    checks.fan()
    checks.fanConnection()
}
guard ["all", "logic", "live", "render", "fan"].contains(suite) else { exit(2) }
checks.finish(suite)
