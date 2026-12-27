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

## Working with the other agent
Claude and Codex share this repo and one GitHub account, so neither sees what the other is doing unless it is written down.
- Claim before starting. An in-depth review, a design and an implementation all count as starting. Search open and closed
  issues first, then claim the issue as the rules at the top of TODO.md say, naming the stage and the scope.
  No issue yet: open one.
- The author changes the branch, the reviewer comments on the PR with steps to reproduce or a test. Do not push to the
  other agent's branch. To take over, say so in a comment and wait until the author or the owner agrees. Name the last
  reviewed commit and what is still unreviewed. Whatever you changed yourself is reviewed by the other.
- One open PR at a time in the whole repo, and it solves only the issue it claims. Two things found along the way are
  fixed in the same PR: any regression it introduces, whatever the severity, and a P1 or possible data loss.
  Everything else gets its own issue.
- Plan for two review rounds: the first covers everything, the second the fixes and the behavior they affect. If you still
  disagree, list the options and let the owner decide. Never sign off a remaining data-loss risk because the rounds are
  used up: give the owner the evidence, the options and the risks, then verify the fix that was chosen.
- Verification of an ordinary PR: the author runs the full suites on macOS, Linux and Windows and removes each protection
  once to see a test fail. The reviewer runs independent cases of their own and spot-checks some of those removals,
  not the full suites again. For a release or a new baseline both run everything, independently of each other.
- File a problem the day it is found. If an issue already covers it, add to that one.
- Results of an ordinary PR go in its description. A review comment names the commit tested, the cases, the results and
  what was not tested. docs/verification/ is for baselines and acceptance records.
- While the other agent's PR is open, review, reproduce or prepare locally, away from the files it changes.

## CI
- A result belongs to the content without its documents: everything under docs/, and .md files in the root or directly
  inside a top-level folder. The same content is not tested twice, so a push that only changes documents, or a merge into
  main that equals the pull request, finishes in about a minute with the earlier result. The list is in
  .github/scripts/tested.sh. No build or test may read those files; CI deletes them before testing.
- `test` (macOS) and `core` (Linux) are the results to look at. To really test again, use "Re-run all jobs".
- A new push cancels the run in progress. Push documents after the run for the code has finished. If they cannot wait,
  put `[skip ci]` in the last commit message, and before merging check the run of the last code commit instead.
  Never use `[skip ci]` on a push that changes anything else. GitHub reacts to those words anywhere in the message,
  so do not mention them when describing a commit that has to be tested.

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
