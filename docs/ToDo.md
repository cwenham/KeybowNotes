# To do

## Known failing tests

Recorded on 30 November 2026, at commit `2458eba`, running the suite from
`mac/`:

```bash
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang-cache"
swift test --disable-sandbox --cache-path "$PWD/.build/cache"
```

The sandbox flags are needed only where the user's caches are read-only and
SwiftPM's own sandbox can't nest. The results: 745 tests, 2 suites skipped,
5 assertion failures in 2 tests. One was real —
`BuiltInActionsTests.testFieldsAndTheirKinds` lacked the open-app action's new
`toggle` field — and has since been fixed; the rest are below.

### Failing only in the Agents sandbox, not in code

These need macOS services the sandboxed session can't reach. They pass when the
suite is run in a normal logged-in session.

- **`MediaTests.testAnImageCopiedAsItselfIsScaledToSize`** crashes at
  `MediaTests.swift:71` because writing to a private `NSPasteboard` fails with
  no pasteboard server. **`LinkAndClipboardTests.testTheClipboardComesBackAsItWas`**
  fails for the same reason.
- **`MusicLibraryTests.testTheMusicScriptsCompile`** fails because `osacompile`
  can't connect to `com.apple.hiservices-xpcservice`.

To run the rest of the suite around them:

```bash
swift test --disable-sandbox --cache-path "$PWD/.build/cache" \
    --skip MediaTests --skip LinkAndClipboardTests
```
