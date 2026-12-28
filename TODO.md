# TODO

## Waiting for a build
The audit of 2026-12-27 changed the phone and watch apps. The changes are tested and type-checked on the Mac
(`scripts/test_app.sh`) but have not been in an Xcode build or on a device. `scripts/release.sh` ships them. Then check:
- on the watch, an order still lists and matches, and an unsent recording still goes out;
- the watch app killed while an order is sending: the recording goes by itself at the next launch, and is listed once;
- an owner's failure arrives at the responder as `client/menu-app` (`health/responder/bin/ops tally`).

The public key's write access to `restock_items`, `bottle_areas` and `bottles` comes off (a data-layer migration) only
once the owner's phone and watch are both on the build that edits through the hub: an older build writes with that key.

## Jared's to decide
- **Allergens recorded only in a dish's description or talking points.** The assistant is never given those fields, so
  it cannot name them; the app's search does find them. Affected: a salad (wheat), a dessert's biscotti (almond),
  another dessert's crust (wheat), a cream sauce (flour), two cold sauces (Worcestershire) and the seasonal
  burgers (a seeded bun, an aioli), which have no ingredient list at all. Either the ingredients go into those dishes' own lists, from the
  spec book, or the rule on what the assistant sees gets an exception for them.
- **Values that disagree with each other**, for the spec book to settle: one cocktail's garnish (a lemon twist in one field,
  blue cheese olives in its method), one salad's vinaigrette, and the side on a seasonal steak upgrade.
- **Both seasonal cards are past their printed end dates** (August 30 and November 15, 2026). A card comes off only when he says so.
- **Wording** for an answer that was cut off (it ends in `…` now).

## Not covered
- A tester's failures are only in `app_logs`; nothing raises them.
- Nothing reports a Supabase cron job that fails, `menu-restock-clear` (the 6am clear) included: `cron.job_run_details`
  is trimmed after two days and read by nobody. The fix belongs in data-layer and covers every job there.
- Views (taps, the 100 ms response rule, the recorder, StayAwake) have no tests: they need a simulator or a device.

## Ideas
- A real allergen column per dish, filled from the restaurant's own allergen sheet. Today "shellfish" or "gluten" is
  only found where an ingredient or a note says that word.
