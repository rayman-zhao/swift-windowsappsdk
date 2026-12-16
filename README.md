# swift-windowsappsdk

Projects the Windows App SDK namespaces outside XAML for Swift, as the `WinAppSDK` module: composition, input,
windowing, text, dispatching, app lifecycle, app and badge notifications, storage pickers, resources and OAuth. It is a
fork of The Browser Company's [swift-windowsappsdk](https://github.com/thebrowsercompany/swift-windowsappsdk), which is
archived; this fork follows current Windows App SDK versions and the generator changes of the
[swift-winrt](https://github.com/rayman-zhao/swift-winrt) fork.

`projections.json` names what the bindings are generated from: `Microsoft.WindowsAppSDK.Runtime` 2.5.1 and the
packages it is made of (`Microsoft.WindowsAppSDK.Foundation`, `.InteractiveExperiences`, the Windows SDK contracts and
WebView2). Only the namespaces and types in its `include` list are projected — they are added as an app needs them.

The `CWinAppSDK` target ships `Microsoft.WindowsAppRuntime.Bootstrap.dll` for x64 and arm64 as a package resource; an
unpackaged app uses it to load the installed Windows App SDK runtime at start-up. The script passes no `-main_actor`
option: UI work done in a handler for these events needs an explicit hop (`Task { @MainActor in }` or
`MainActor.assumeIsolated`).

## Workflow

1. Build the generator from the sibling checkout first (`cmake --preset release` and `cmake --build --preset release`
   in `..\swift-winrt`); the script uses that executable rather than the published SwiftWinRT package;
2. Modify the "package" and "dependencies" in projections.json as needed;
3. Modify the "include" and "exclude" in projections.json as needed; a namespace that swift-cwinrt does not know yet
   must be added to its projections.json first;
4. Run generate-bindings.ps1 from the repo root; it restores the NuGet packages into `.packages/`, writes the generator
   output to `.generated/`, copies the `WinAppSDK` project over `Sources/WinAppSDK/Generated` and the bootstrap DLL
   into `Sources/CWinAppSDK/nuget/bin/<arch>`;
5. Check `git diff --numstat`: a pure addition only inserts lines;
6. Run swift build.
