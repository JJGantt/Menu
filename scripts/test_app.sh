#!/bin/bash
# The app's logic, tested on the Mac without a device, a simulator or an Xcode build: searches, what the
# assistant is told is in each dish, orders, unsent recordings and failure reports. Every request is answered
# by the test itself (Tests/StubNetwork.swift), and its files go to a throwaway home folder.
# Then the phone and watch apps are type-checked, which catches what would not compile. `--quick` skips that.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
cat > "$out/Secrets.swift" <<'SWIFT'
enum Secrets { static let anthropicAPIKey = "test-key"; static let supabaseKey = "test-key" }
SWIFT
# The test's key counts as the owner's, so what only the owner's devices do can be tested.
hash=$(printf test-key | shasum -a 256 | cut -d' ' -f1)
sed "s/ownerKeyHashes: Set<String> = \[/&\"$hash\", /" MenuApp/ConfigModels.swift > "$out/ConfigModels.swift"
shared=(MenuModels CocktailModels WineModels RestockModels Orders AnthropicClient ChatEngine AppLogger CrashReport SupabaseClient OwnerHub)
files=(); for f in "${shared[@]}"; do files+=("MenuApp/$f.swift"); done
swiftc -swift-version 5 -suppress-warnings -parse-as-library -module-cache-path "$out/mc" -o "$out/t" \
    "${files[@]}" MenuWatch/OrderOutbox.swift "$out/Secrets.swift" "$out/ConfigModels.swift" \
    Tests/StubNetwork.swift Tests/AppTests.swift
mkdir "$out/home"
CFFIXED_USER_HOME="$out/home" "$out/t"
[ "${1:-}" = "--quick" ] && exit 0
check() { # sdk target files...
    local sdk=$1 target=$2; shift 2
    xcrun swiftc -typecheck -swift-version 5 -suppress-warnings -module-cache-path "$out/mc" \
        -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" -target "$target" "$@" "$out/Secrets.swift"
    echo "ok   $sdk type-checks"
}
phone=(); for f in MenuApp/*.swift; do [ "$f" = MenuApp/Secrets.swift ] || phone+=("$f"); done
check iphoneos arm64-apple-ios16.0 "${phone[@]}"
check watchos arm64_32-apple-watchos11.0 "${files[@]}" MenuApp/ConfigModels.swift MenuApp/APIKeyStore.swift \
    MenuWatch/*.swift MenuWatchWidgets/OpenAppIntent.swift
