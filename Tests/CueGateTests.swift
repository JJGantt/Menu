// Run by scripts/test_cue_gate.sh, compiled with MenuWatch/CueGate.swift.
@main
struct CueGateTests {
    static func main() {
        var clock = 100.0
        var failed = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok" : "FAIL", what); if !ok { failed += 1 } }

        let gate = CueGate(now: { clock })
        check("open before any chirp", !gate.closed)
        gate.close(for: 1.14)
        check("closed while the chirp sounds", gate.closed)
        gate.open()
        check("open once the chirp's callback fires", !gate.closed)

        gate.close(for: 1.14)
        clock += 1.1
        check("still closed inside its limit", gate.closed)
        clock += 0.1
        check("open past its limit with no callback", !gate.closed)

        gate.close(for: 1.14)
        check("closed again by the next chirp", gate.closed)
        if failed > 0 { fatalError("\(failed) failed") }
    }
}
