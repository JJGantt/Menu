// Run by scripts/test_app.sh. Every dish, drink and order here is made up.
import Foundation

@main
@MainActor
struct AppTests {
    static var failed = 0
    static func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }

    static func main() async {
        URLProtocol.registerClass(StubNetwork.self)
        search()
        skeleton()
        seasonal()
        await orders()
        await answers()
        await restock()
        await failures()
        outbox()
        if failed > 0 { print("\(failed) failed"); exit(1) }
    }

    static func dish(_ json: String) -> Dish { try! JSONDecoder().decode(Dish.self, from: Data(json.utf8)) }

    static let loaf = dish("""
    {"name":"Test Loaf","section":"Mains","menu_name":"The House Loaf","price":20,
     "portion":[{"ingredient":"One"},{"ingredient":"Two"},{"ingredient":"Three"},{"ingredient":"Four"},{"ingredient":"Five"},
                {"ingredient":"Six"},{"ingredient":"Seven"},{"ingredient":"Eight"},{"ingredient":"Cashew Butter","amount":"1 oz","prep":"browned"}],
     "garnish":[{"ingredient":"Pecorino","prep":"dusted with sumac"}],
     "ingredients":{"rub":["Mustard seed"],"components":["Fish sauce"],"note":"NOT vegetarian"},
     "notes":["Contains bacon"],"variants":{"lunch":"Served on brioche"},
     "extra":{"baked_portions":[{"ingredient":"Crab Mix"}],"page":4}}
    """)

    static func search() {
        for q in ["cashew", "browned", "pecorino", "sumac", "mustard", "fish sauce", "vegetarian", "bacon", "brioche", "crab", "house loaf"] {
            check("a dish is found by \(q)", dishMatches(loaf, query: q))
        }
        check("a dish is not found by what it does not have", !dishMatches(loaf, query: "walnut"))
        check("accents do not matter", dishMatches(dish(#"{"name":"X","section":"S","portion":[{"ingredient":"Leek Purée"}]}"#), query: "puree"))
        let drink = Cocktail(name: "Test Fizz", glass: "Coupe", garnish: "Blue cheese olives", service: "Up",
                             ingredients: [], prep: ["Shake with egg white"])
        check("a drink is found by its garnish", cocktailMatches(drink, query: "blue cheese"))
        check("a drink is found by its method", cocktailMatches(drink, query: "egg white"))
        check("a drink is not found by what it does not have", !cocktailMatches(drink, query: "almond"))
    }

    static func skeleton() {
        let bare = dish(#"{"name":"Bare Plate","section":"Mains"}"#)
        let menu = MenuData(groups: [MenuGroup(id: "d", title: "Dinner", sort: 1, sections: ["Mains"])], dishesByGroup: ["d": [loaf, bare]])
        let text = foodMenuSkeleton(menu)
        for part in ["Cashew Butter", "browned", "Pecorino", "sumac", "Mustard seed", "Fish sauce", "NOT vegetarian", "Contains bacon",
                     "brioche", "Crab Mix", "The House Loaf"] {
            check("the assistant is told: \(part)", text.contains(part))
        }
        let bareLine = text.split(separator: "\n").first { $0.contains("Bare Plate") } ?? ""
        check("a dish with no ingredients recorded says so", bareLine.contains(Dish.noIngredientList))
        check("a dish with them does not", text.components(separatedBy: Dish.noIngredientList).count == 2)
        check("looked up on its own, it says so too", bare.detailForModel.notes == [Dish.noIngredientList])
        check("the extra list survives being sent to the assistant",
              String(data: try! JSONEncoder().encode(loaf.detailForModel), encoding: .utf8)!.contains("Crab Mix"))
    }

    static func seasonal() {
        let twin = dish(#"{"name":"Soup","section":"Starters","price":9,"portion":[{"ingredient":"Cream"}],"notes":["Has shellfish stock"]}"#)
        let stub = dish(#"{"name":"Soup","section":"Card","notes":["Recipe details to follow"]}"#)
        let filled = stub.fillingRecipeDetails(from: twin)
        check("a card's dish carries its twin's warnings", filled.notes?.contains("Has shellfish stock") == true)
        check("it never borrows the portion or price", filled.portion == nil && filled.price == nil)
        check("and still says its recipe is missing", filled.notes?.contains("Recipe details to follow") == true && !filled.hasIngredientList)
        let own = dish(#"{"name":"Soup","section":"Card","notes":["Served cold"]}"#).fillingRecipeDetails(from: twin)
        check("its own notes come first and hide nothing", own.notes == ["Served cold", "Has shellfish stock"])
    }

    // MARK: orders

    static let row: [String: Any] = ["id": "11111111-1111-4111-8111-111111111111", "created_at": "2026-01-01T00:00:00Z", "kind": "other",
                                     "name": "soup", "qty": 1]
    static let prompt: [[String: Any]] = [["data": ["orders_heard": "rules", "orders_match": "rules"]]]

    /// Runs the first pass with the model answering `model` and the hub's order route answering `hub`.
    static func take(_ model: String, hub: (Int, Any) = (200, ["added": [row], "orders": [row]])) async -> Result<[Order], Error> {
        StubNetwork.reset { call in
            if call.url.contains("anthropic") { return (200, model) }
            if call.url.contains("app_content") { return (200, prompt) }
            if call.url.contains("/api/cg/orders") { return hub }
            return (201, "")
        }
        do { return .success(try await OrderTaker.write("one soup", store: OrderStore(), interactionId: UUID(), sessionId: "t")) }
        catch { return .failure(error) }
    }
    static func threw<T>(_ r: Result<T, Error>) -> Bool { if case .failure = r { return true }; return false }

    static func orders() async {
        let one = #"{"items":[{"name":"soup","qty":1}]}"#
        let listed = await take(StubNetwork.model(tool: "add_orders", input: one, stop: "tool_use"))
        check("an order is listed", (try? listed.get().map(\.name)) == ["soup"])
        let choice = StubNetwork.calls(to: "anthropic").first?.body["tool_choice"] as? [String: Any]
        check("the order pass asks for a single call", choice?["type"] as? String == "auto" && choice?["disable_parallel_tool_use"] as? Bool == true)
        let split = await take(StubNetwork.model(tool: "add_orders", input: one, second: #"{"items":[{"name":"steak","qty":1}]}"#, stop: "tool_use"))
        var again = false
        if case .failure(let e) = split { again = e is OrderTaker.CalledAgain }
        check("an order split over two calls is a failure, not half a success", again)
        check("and only the first call is written", StubNetwork.calls(to: "/api/cg/orders").count == 1)
        check("a second call with nothing in it is not", (try? await take(StubNetwork.model(tool: "add_orders", input: one, second: #"{"items":[]}"#, stop: "tool_use")).get().count) == 1)
        let nothing = await take(StubNetwork.model(tool: "add_orders", input: #"{"items":[]}"#, stop: "tool_use"))
        check("nothing new ordered is not a failure", (try? nothing.get())?.isEmpty == true)
        check("no call to the order tool is a failure", threw(await take(StubNetwork.model(text: "Sure!", stop: "end_turn"))))
        check("a call cut short is a failure", threw(await take(StubNetwork.model(tool: "add_orders", input: #"{"items":[{"na"#, stop: "max_tokens"))))
        check("a call with no items list is a failure", threw(await take(StubNetwork.model(tool: "add_orders", input: "{}", stop: "tool_use"))))
        check("a write the hub refuses every time is a failure",
              threw(await take(StubNetwork.model(tool: "add_orders", input: one, stop: "tool_use"), hub: (502, ["error": "x"]))))
        check("an answer the app cannot read is a failure",
              threw(await take(StubNetwork.model(tool: "add_orders", input: one, stop: "tool_use"), hub: (200, ["orders": "?"]))))

        // The menu pass: an emptied note is not sent, a rewritten one is.
        let order = try! JSONDecoder().decode(Order.self, from: JSONSerialization.data(withJSONObject: row))
        let menu = MenuData(groups: [MenuGroup(id: "d", title: "D", sort: 1, sections: [])], dishesByGroup: ["d": [dish(#"{"name":"Soup","section":"S"}"#)]])
        for (note, sent) in [("", nil), ("no cream", "no cream")] as [(String, String?)] {
            let input = #"{"rows":[{"row":"\#(order.id)","kind":"dish","menu_id":"Soup","note":"\#(note)"}]}"#
            StubNetwork.reset { call in
                if call.url.contains("anthropic") { return (200, StubNetwork.model(tool: "standardize", input: input, stop: "tool_use")) }
                if call.url.contains("app_content") { return (200, prompt) }
                return (200, ["orders": [row]])
            }
            try? await OrderTaker.standardize([order], store: OrderStore(), menu: menu, bottles: [], cocktails: [], interactionId: UUID(), sessionId: "t")
            let update = (StubNetwork.calls(to: "standardize").first?.body["updates"] as? [[String: Any]])?.first
            check("the menu pass \(sent == nil ? "never empties a note" : "sends a rewritten note")",
                  update?["name"] as? String == "Soup" && update?["note"] as? String == sent && (sent != nil || update?["note"] == nil))
        }

        // Done, with the hub down: the row leaves at once and comes back.
        let store = OrderStore()
        StubNetwork.reset { _ in (200, ["orders": [row]]) }
        await store.refresh()
        StubNetwork.reset { _ in nil }
        await store.done(order.id)
        check("an order whose Done was not saved comes back", store.orders.map(\.id) == [order.id])
        await store.clearAll()
        check("a clear that was not saved puts the list back", store.orders.count == 1)
    }

    // MARK: answers

    static func ask(_ model: String) async -> String? {
        StubNetwork.reset { $0.url.contains("anthropic") ? (200, model) : (201, "") }
        return try? await AnthropicClient.chatWithTools(question: "q", history: [], systemStable: "s", systemDynamic: "d", tools: [],
                                                        interactionId: UUID(), sessionId: "t", finishAfterTools: false, model: nil).answer
    }

    static func answers() async {
        check("a finished answer is as written", await ask(StubNetwork.model(text: "Three dishes", stop: "end_turn")) == "Three dishes")
        check("a question may call several tools at once", StubNetwork.calls(to: "anthropic").first?.body["tool_choice"] == nil)
        check("one that hit the length limit shows it stopped", await ask(StubNetwork.model(text: "Three dishes", stop: "max_tokens")) == "Three dishes…")
    }

    static func restock() async {
        let store = RestockStore()
        let item: [String: Any] = ["product_id": "b1", "product_kind": "liquor", "quantity": 3, "added_at": "2026-01-01T00:00:00Z"]
        StubNetwork.reset { _ in (200, [item]) }
        await store.refresh()
        StubNetwork.reset { _ in nil }
        check("a list that cannot be read says so", threw(await result { try await store.fetch() }))
        check("a clear that is not saved throws", threw(await result { try await store.clearAll() }))
        check("and the list is back, the read failing too", store.items.map(\.quantity) == [3])
    }
    static func result(_ work: () async throws -> Void) async -> Result<Void, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    // MARK: failures reach the hub

    static func settle(_ done: () -> Bool) async { for _ in 0..<60 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }

    static func failures() async {
        await settle { false }   // what the tests above set off
        FailureOutbox.save([])
        StubNetwork.reset { $0.url.contains("failures") ? nil : (201, "") }
        await AppLogger.shared.failure("made_up", SupabaseClient.SBError.http(403, "no"), what: "menu_dishes")
        await settle { !StubNetwork.calls(to: "failures").isEmpty }
        try? await Task.sleep(for: .milliseconds(200))
        check("a failure waits on disk while the hub cannot be reached", FailureOutbox.load().map { $0["kind"] } == ["made_up"])
        StubNetwork.reset { _ in (204, "") }
        await AppLogger.shared.sendFailures()
        await settle { FailureOutbox.load().isEmpty }
        let sent = (StubNetwork.calls(to: "failures").first?.body["failures"] as? [[String: Any]])?.first
        check("and goes when it can", FailureOutbox.load().isEmpty && sent?["tool"] as? String == "menu_dishes" && (sent?["error"] as? String)?.contains("403") == true)
        let knew = sent?["diagnostic"] as? [String: Any]
        check("with the place it failed and the errors under it", (knew?["at"] as? String)?.contains("AppTests.swift:") == true && (knew?["errors"] as? [Any])?.isEmpty == false)

        // A crash of an earlier run goes the same way, whole.
        StubNetwork.reset { _ in (204, "") }
        let crash = try! JSONDecoder().decode(CrashReport.self, from: Data(#"{"kind":"crash","signal":5,"threads":[{"crashed":true,"frames":[[0,16]]}]}"#.utf8))
        await AppLogger.shared.ended(crash)
        await settle { !StubNetwork.calls(to: "failures").isEmpty }
        let ended = (StubNetwork.calls(to: "failures").first?.body["failures"] as? [[String: Any]])?.first
        check("a crash is sent with its threads", ended?["kind"] as? String == "app_crash" && ((ended?["diagnostic"] as? [String: Any])?["threads"] as? [Any])?.count == 1)
        await settle { FailureOutbox.load().isEmpty }

        // A read the database answers but the app cannot use is reported; one with no network is not.
        StubNetwork.reset { call in
            if call.url.contains("menu_test") { return (200, ["not": "a list"]) }
            return (204, "")
        }
        let read: [String]? = await SupabaseClient.shared.getCached(path: "menu_test", key: "menu_test")
        await settle { !StubNetwork.calls(to: "failures").isEmpty }
        check("a read that does not decode is reported", read == nil && !StubNetwork.calls(to: "failures").isEmpty)
        await settle { FailureOutbox.load().isEmpty }
        StubNetwork.reset { _ in nil }
        let _: [String]? = await SupabaseClient.shared.getCached(path: "menu_test2", key: "menu_test2")
        try? await Task.sleep(for: .milliseconds(200))
        check("no network is not", FailureOutbox.load().isEmpty)
    }

    // MARK: unsent recordings

    static func outbox() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func clip() -> Recorder.Clip {
            let url = base.appendingPathComponent(UUID().uuidString + ".tmp")
            try! Data(repeating: 0, count: 18_000).write(to: url)
            return .init(url: url, duration: 2)
        }
        let (a, b) = (UUID(), UUID())
        let box = OrderOutbox(base: base)
        box.keep(clip(), id: a); box.keep(clip(), id: b)
        check("the oldest goes first", box.next?.id == a)
        box.refuse(a)
        check("an unreadable one lets the next go", box.next?.id == b)
        check("and stays listed", box.items.map(\.id) == [a, b])
        let again = OrderOutbox(base: base)
        check("both hold after a restart", again.next?.id == b && again.items.count == 2)
        let folder = again.url(of: again.items[0]).deletingLastPathComponent()
        for f in try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where f.pathExtension != "m4a" {
            try! Data("broken".utf8).write(to: f)
        }
        let lost = OrderOutbox(base: base)
        check("a broken index loses no recording", Set(lost.items.map(\.id)) == [a, b])

        // A fresh recording is on disk from the moment it stops, and nothing else sends it meanwhile.
        let c = UUID()
        let fresh = clip()
        let going = lost.send(fresh, id: c)
        check("a recording is sent from the outbox", going.url != fresh.url && FileManager.default.fileExists(atPath: going.url.path)
              && !FileManager.default.fileExists(atPath: fresh.url.path))
        lost.refuse(a); lost.refuse(b)
        check("one being sent is not sent again meanwhile", lost.next == nil)
        check("nor shown as unsent", Set(lost.waiting.map(\.id)) == [a, b])
        check("the app killed while sending, it goes at the next launch", OrderOutbox(base: base).next?.id == c)
        lost.keep(going, id: c); lost.sent(c)
        check("one that could not be sent waits, once", lost.next?.id == c && lost.items.filter { $0.id == c }.count == 1)
        check("with its recording", FileManager.default.fileExists(atPath: going.url.path))
        lost.remove(c)
        check("one that is listed leaves", lost.next == nil && !FileManager.default.fileExists(atPath: going.url.path)
              && !OrderOutbox(base: base).items.contains { $0.id == c })
        let gone = Recorder.Clip(url: base.appendingPathComponent("missing.tmp"), duration: 1)
        check("one that cannot be moved is sent from where it is", lost.send(gone, id: UUID()).url == gone.url)
        lost.remove(a); lost.remove(b)
        check("a discarded one is gone for good", OrderOutbox(base: base).items.isEmpty)
    }
}
