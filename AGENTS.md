# Rules for coding agents in this repo

## File size
- Source files (.swift, .cs, .xaml, .xaml.cs): max 800 lines. Test files: max 1,200. Generated files are exempt.
- A file over its limit gets split before anything is added to it.
- Ratchet: files listed in the size baseline may only shrink. When one shrinks, lower its number in the same PR.
- Splitting a class into partial-class or extension files is not splitting; responsibility must move into a new type.
  The baseline also tracks member counts of WorkbenchModel on both platforms (functions, @Published / observable
  properties); those may only go down.
- Until the automated check lands, check these by hand before every PR.

## Structure
- New features get their own type (store, service), never added to a class on the baseline.
- External dependencies (CLI processes, network, file system) are passed in with a production default,
  e.g. `init(runner: CLIRunning = CLIProcessRunner())`, so tests can use fakes. No DI container.
- Shared logic lives in core/; macos/ and windows/ hold only the interface and what belongs to that system.
- core/Sources/AIROOMCore and windows/AIROOMCore import no UI framework: no SwiftUI, AppKit, Combine, WinUI, WPF.
- Package.swift is at the repository root; run swift build and swift test from there. After editing it, set
  originHash in Package.resolved to the SHA-256 of Package.swift, or a Mac build deletes that file.
- No abstraction without a second implementation; a test fake counts as one.

## Review after every round
- After each round of changes (each commit, or each PR in a stack), before calling it done:
  - Check the changed code against SOLID: responsibilities, dependencies, interfaces that grew.
  - Check that no new bug came in: compare moved or rewritten functions with the originals,
    run the full test suite, and look for behavior the change altered by accident.
- Report what was checked, what was found, and what was left for later.
  A problem found here is fixed in the same round or written down as a follow-up.
- A change made for SOLID says why in its commit message: the principle, what was wrong before,
  and any trade-off accepted (for example a wider interface kept because a narrower one would
  need an abstraction with a single implementation).

## Pull requests
- Refactors and bug fixes go in separate PRs. A refactor PR changes no behavior and no save format.
  A bug found during a refactor is noted and fixed in its own PR.
- Old save files kept as test fixtures must still load after every refactor.
- Work on a branch and open a PR; never push to main.

## TODO.md
- When adding, claiming, dropping or resolving an item in TODO.md, sign and timestamp it
  as the rules at the top of TODO.md say. Those rules are the only copy; do not restate them here.

## Current size baselines
```
1341 windows/AIROOMApp/ViewModels/WorkbenchModel.Project.cs
1190 windows/AIROOMApp/ViewModels/WorkbenchModel.cs
1139 windows/AIROOMApp/Views/ProjectsPage.xaml.cs
1065 windows/AIROOMCore/ProjectFlow.cs
 892 windows/AIROOMApp/ViewModels/WorkbenchModel.Lounge.cs
 882 windows/AIROOMCore/ZCode.cs
```

macOS `WorkbenchModel` member baseline (including extensions): 30 functions, 2 instance `var` properties (including computed properties), and 2 `@Published` properties.
