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
- macos/Sources/AIROOMCore and windows/AIROOMCore import no UI framework: no SwiftUI, AppKit, Combine, WinUI, WPF.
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
- Sign and timestamp per item (one top-level bullet), not per section.
- Adding an item: end its first line with `（新增：<署名>，<時間>）`.
- Claiming an item before working on it: add a sub-bullet `認領：<署名>，<時間>`.
  Dropping a claim: add `放棄認領：<署名>，<時間>` so others know it is free again.
- Resolving an item: add `已解決：<署名>，<時間>，<PR 或 commit>`, then move the item to 已完成.
- 署名 names who actually did it: the agent (for example `Claude Code`, `Codex`) or the person
  (`GangeWang`). 時間 is local time with its offset, taken from `date '+%Y-%m-%d %H:%M %z'`
  at the moment of writing, never guessed.
- Items written before this rule have no signature. Leave them as they are; do not invent an
  author or a time for them. They get signatures from the next claim or resolution onward.

## Current size baselines
```
1341 windows/AIROOMApp/ViewModels/WorkbenchModel.Project.cs
1190 windows/AIROOMApp/ViewModels/WorkbenchModel.cs
1139 windows/AIROOMApp/Views/ProjectsPage.xaml.cs
1065 windows/AIROOMCore/ProjectFlow.cs
 892 windows/AIROOMApp/ViewModels/WorkbenchModel.Lounge.cs
 882 windows/AIROOMCore/ZCode.cs
```

macOS `WorkbenchModel` member baseline (including extensions): 48 functions, 29 instance `var` properties (including computed properties), and 3 `@Published` properties.
