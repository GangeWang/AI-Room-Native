# Run in a disposable copy made with git archive. Only adds five test files.
from pathlib import Path as P
q=P.cwd()
assert not (q/'.git').exists() and (q/'Package.swift').is_file()
host=P('cli/Tests/AIROOMHostTests/ProjectReopeningPromptTests.swift')
native=P('macos/Tests/AIROOMNativeTests/ProjectInputFieldTests.swift')
files={}
for keep in ['work','baseline','preparing']:
 tag='R519'+keep.title()
 paths=[(native,'ProjectInputFieldTests')]
 if keep!='preparing':paths.append((host,'ProjectReopeningPromptTests'))
 for f,name in paths:
  body=(q/f).read_text().replace('class '+name+':','class '+tag+name+':')
  if f==native:
   mark='        flow.plan = FlowPlan'
   fileset='round.changes = [FileChange(path: "test.txt", kind: .modified)]' if keep!='preparing' else 'round.changes = []'
   state='try FileManager.default.createDirectory(at: stage.appendingPathComponent("'+keep+'"), withIntermediateDirectories: true)' if keep!='preparing' else 'try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)\n        try Data().write(to: stage.appendingPathComponent("preparing"))'
   assert body.count(mark)==1
   body=body.replace(mark,'''        let stage = disk.root.appendingPathComponent("flows/\\(flow.id)/rounds/\\(round.id)", isDirectory: true)
        '''+fileset+'''
        '''+state+'''
'''+mark)
   body=body.replace('        let window = NSWindow(','''        var confirmations = 0
        let isolated = ProjectFlowStore(archiveStore: model.archiveStore, activity: model.activity, status: model.status,
            session: model.lifecycle.host.projectSession, quotas: model.quotas, lounge: model.lifecycle.host.loungeSession,
            confirmMissing: { _, _ in confirmations += 1; return nil })
        let window = NSWindow(''').replace('FlowDetailView(store: model.projectFlow,','FlowDetailView(store: isolated,')
   assert 'FlowDetailView(store: isolated,' in body and 'confirmMissing:' in body and 'store: model.projectFlow' not in body
   body=body.replace('        XCTAssertTrue(runner.requests.isEmpty)','        XCTAssertEqual(confirmations, '+('0' if keep=='preparing' else '1')+')\n        XCTAssertTrue(runner.requests.isEmpty)')
   if keep!='preparing':
    old='try await waitFor { model.status.message?.contains("4,000") == true }'
    assert old in body
    body=body.replace('let draft = String(repeating: "字", count: 4_000) + "末"','let draft = "請修正副標，保留本文。"').replace(old,'try await waitFor { confirmations == 1 }')
   body=body.replace('        let field = try XCTUnwrap(input(placeholder, in: host))','''        XCTAssertNil(button("重新讀取變更", in: host))
        let field = try XCTUnwrap(input(placeholder, in: host))''')
  else:
   assert body.count('        try FileManager.default.removeItem(at: stage)')==1
   body=body.replace('        try FileManager.default.removeItem(at: stage)','        try FileManager.default.removeItem(at: stage.appendingPathComponent("'+('work' if keep=='baseline' else 'baseline')+'"))')
   body=body.replace('        bench.host.state.persist()','''        bench.host.state.persist()
        try await bench.open(bench.key)
        XCTAssertNil(bench.object("acceptance")["readError"])
        XCTAssertEqual(bench.object("acceptance")["count"] as? Int, 1)
        let listed = try await bench.project("changes")
        XCTAssertEqual((listed as? [[String:Any]])?.count, 1)''')
   body=body.replace('XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))','XCTAssertTrue(FileManager.default.fileExists(atPath: stage.appendingPathComponent("'+keep+'").path))\n        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.appendingPathComponent("'+('work' if keep=='baseline' else 'baseline')+'").path))')
  to=q/f.parent/(tag+name+'.swift')
  assert not to.exists()
  files[to]=body

assert len(files)==5
for file, code in files.items():
    if 'InputField' in file.name:
        assert 'confirmMissing: {' in code and 'FlowDetailView(store: isolated,' in code
    assert file.resolve().is_relative_to(q)
    with file.open('x',encoding='utf-8') as target:
        target.write(code)

exp=r'R519(Work|Baseline|Preparing)Project(InputFieldTests/testReturnKeepsRejectedText|ReopeningPromptTests/test(TheReturnActionCanRepeatTheOriginalTasks|AddingATaskCanKeepAlreadyCompletedWork|ContinuingAnOlderPlanWithOpenTasksAlsoRequiresAnAnswer))$'
print(exp)
