using AIROOM.Client;
using AIROOM.Client.Tests;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

class Verify
{
    const string Agent = "Claude Code", Previous = "第一行甲 😸\n沒送出的 café", Partial = "unfinished 回覆";
    static readonly Guid TopicId = Guid.NewGuid(), Answer = Guid.NewGuid();
    static readonly string Key = Guid.NewGuid().ToString("N");
    static readonly byte[] Expected = Encoding.UTF8.GetBytes("QA 原始資料\n🍵\n");
    static readonly DirectoryInfo Case = Directory.CreateTempSubdirectory("b1-probe-");
    static string Exe = "";
    static Guid Attachment;
    static void Need(bool ok, string note) { if (!ok) throw new Exception(note); }
    static string FileAt(string name) => Path.Combine(Case.FullName, name).Replace('\\','/');
    static void Seed(string location, bool message)
    {
        OfflineProfile.Seed(location);
        if (!message) return;
        var file = Path.Combine(location, "state.json");
        var root = JsonNode.Parse(File.ReadAllBytes(file))!;
        root["conversations"] = JsonSerializer.SerializeToNode(new [] { new {
            id = TopicId, agent = Agent, title="QA", updatedAt=800000011, draft = Previous,
            sessionID = "old", sessionThrough = Answer,
            messages = new [] { new { id = Answer, role="assistant", body = Partial, createdAt=800000010, delivery="inProgress" } }
        }});
        File.WriteAllBytes(file, JsonSerializer.SerializeToUtf8Bytes(root));
    }
    sealed record Draft(string Text, int Edit);
    sealed record Topic(Guid Id, bool Continues, bool CanProposeMemories);
    sealed record Message(string Body, string? State);
    sealed record Item(Guid Id);
    sealed record Copy(string Id, bool IsBeforeRestore);
    sealed class App : IAsyncDisposable
    {
        readonly BlockingCollection<Action> queue = [];
        readonly HostClient host;
        readonly HostView desk, settings;
        int count;
        public App(string root)
        {
            host = new HostClient(() => new HostProcess(Exe, OfflineProfile.ForChild(Case, Environment.GetEnvironmentVariable("PATH")), inheritEnvironment:false), root, queue.Add);
            host.Start();
            var shell = host.Open("shell");
            desk = host.Open("desk",Agent);
            settings = host.Open("settings");
            Run(() => shell.Value<bool>("isLoaded") && desk.IsCurrent && settings.IsCurrent,"load");
            Need(shell.Value<string>("storage") == "saved","storage");
        }
        public async ValueTask DisposeAsync() => Need(await host.Quit() == null, "quit");
        void Run(Func<bool> until, string name)
        {
            var time = Stopwatch.StartNew();
            while (!until()) {
                Need(host.State != HostState.Failed && time.Elapsed.TotalSeconds < 20, name + " " + host.State + " " + host.Failure?.Code);
                if (queue.TryTake(out var action, 20)) action();
            }
        }
        Item[] Files => desk.Value<Item[]>("attachments") ?? [];
        IReadOnlyList<Copy> Copies => settings.Entries<Copy>("backups");
        public async Task Check(string text, bool available=true)
        {
            Run(()=> desk.Value<Draft>("draft")?.Text == text && Files.Length == 1, "draft and attachment");
            Need(desk.Value<Topic>("topic") is { Continues:false, CanProposeMemories:false } topic && topic.Id == TopicId, "topic and flags");
            Need(desk.Entries<Message>("messages").Single() == new Message(Partial, "interrupted"), "partial");
            Need(Files.Single().Id == Attachment, "attachment identity");
            if (!available) {
                try {
                    _=await host.Call<string>("attachment.read", new {id=Attachment});
                    throw new Exception("old file should be missing");
                } catch(HostException problem) when(problem.Code=="noSuchAttachment") { return; }
            }
            var bytes = await host.Call<string>("attachment.read", new {id=Attachment});
            Need(Convert.FromBase64String(bytes!).SequenceEqual(Expected), "attachment bytes");
        }
        public async Task Attach()
        {
            var file = FileAt("qa.txt");
            File.WriteAllBytes(file,Expected);
            await host.Call("desk.attach", new { agent=Agent, files=new[]{file},topic=TopicId });
            Run(()=> Files.Length==1,"attach");
            Attachment = Files.Single().Id;
        }
        public async Task<Stopwatch> Edit(string text)
        {
            var watch = Stopwatch.StartNew();
            await host.Call("desk.draft", new {agent=Agent, text, edit=++count});
            Run(()=>desk.Value<Draft>("draft") == new Draft(text,count), "ack");
            return watch;
        }
        public async Task Export(string path) => await host.Call("settings.export",new {path,password=Key});
        public async Task Import(string path)
        {
            await host.Call("settings.openExport",new {path,password=Key});
            await host.Call("settings.importExport",new {id=path});
        }
        public async Task<string> Backup()
        {
            var before = Copies.Select(x=>x.Id).ToHashSet();
            await host.Call("settings.backUp");
            Run(()=>Copies.Any(x=>!before.Contains(x.Id)&& !x.IsBeforeRestore),"backup list");
            return Copies.Single(x=>!before.Contains(x.Id)&& !x.IsBeforeRestore).Id;
        }
        public async Task<string> Restore(string id, bool auto)
        {
            var old = Copies.Select(x=>x.Id).ToHashSet();
            await host.Call("settings.previewBackup",new {id});
            if (auto) await Edit("automatic backup draft");
            await host.Call("settings.restoreBackup",new {id});
            Run(()=>Copies.Any(x=>x.IsBeforeRestore && !old.Contains(x.Id)),"pre-restore");
            return Copies.Single(x=>x.IsBeforeRestore && !old.Contains(x.Id)).Id;
        }
    }
    static async Task Main(string[] args)
    {
        Need(Process.GetCurrentProcess().ProcessorAffinity.ToInt64()==255, "CPU");
        Exe = Path.GetFullPath(args.Single());
        Need(File.Exists(Exe), "host");
        var a=FileAt("A"); Seed(a,true);
        await using(var setup=new App(a)) {await setup.Attach();await setup.Check(Previous);}
        int seq=0;
        foreach(var text in new[] {"目的端原稿 💾", ""}) {
            string which=text.Length==0?"empty":"text";
            var early=FileAt("fast"+seq+".airoomexport");
            var late=FileAt("late"+seq+".airoomexport");
            await using(var source=new App(a)) {
                await source.Edit(Previous); await Task.Delay(1400);
                var watch=await source.Edit(text);
                long ms=watch.ElapsedMilliseconds;
                await source.Export(early);
                Need(ms<800,"missed export deadline");
                Console.WriteLine("CASE export "+which+" acknowledged_ms="+ms+" complete_ms="+watch.ElapsedMilliseconds);
                await Task.Delay(2200);
                await source.Export(late);
            }
            foreach (var file in new[]{early,late}) {
                var b=FileAt("B"+ ++seq); Seed(b,false);
                await using(var target=new App(b)){await target.Import(file);await target.Check(text);}
                await using(var opened=new App(b))await opened.Check(text);
                Console.WriteLine("CASE "+(file==early?"immediate":"delayed")+" import-reopen "+which+" ok");
            }
            string copy;
            await using(var source=new App(a)) {
                await source.Edit(Previous); await Task.Delay(1400);
                var watch=await source.Edit(text);
                long ms=watch.ElapsedMilliseconds;
                copy=await source.Backup();
                Need(ms<800,"missed backup deadline");
                Console.WriteLine("CASE backup "+which+" acknowledged_ms="+ms+" complete_ms="+watch.ElapsedMilliseconds);
                string rescue=await source.Restore(copy,true);
                await source.Check(text);
                await source.Restore(rescue,false);
                await source.Check("automatic backup draft");
                await source.Restore(copy,false);
                await source.Check(text);
            }
            await using(var opened=new App(a))await opened.Check(text);
            Console.WriteLine("CASE manual+automatic restore-reopen "+which+" ok");
        }
        // Move only this synthetic, already-persisted file. The destination
        // import must keep its reference and the edit without claiming bytes.
        var asset = Directory.EnumerateFiles(Path.Combine(a,"attachments"),"*.aesgcm")
            .Single(n=>Guid.TryParse(Path.GetFileNameWithoutExtension(n), out var id) && id==Attachment);
        var held=FileAt("held-qa-only.bin");
        var missingExport=FileAt("missing.airoomexport");
        var restored=FileAt("restored"); Seed(restored,false);
        File.Move(asset,held);
        try {
            await using(var source=new App(a)){
                await source.Check("",false);
                var watch=await source.Edit("edit during old loss");
                var ms=watch.ElapsedMilliseconds;
                await source.Export(missingExport);
                Need(ms<800,"late edit");
                Console.WriteLine("CASE old-missing export acknowledged_ms="+ms+" complete_ms="+watch.ElapsedMilliseconds);
                await Task.Delay(1200);
                watch=await source.Edit("rescue after loss");
                ms=watch.ElapsedMilliseconds;
                var backup=await source.Backup();
                Need(ms<800,"late backup");
                Console.WriteLine("CASE old-missing backup acknowledged_ms="+ms+" complete_ms="+watch.ElapsedMilliseconds);
                await source.Edit("overwrite QA");
                await source.Restore(backup,false);
                await source.Check("rescue after loss",false);
            }
            await using(var target=new App(restored)){
                await target.Import(missingExport);
                await target.Check("edit during old loss",false);
            }
            await using(var opened=new App(restored))await opened.Check("edit during old loss",false);
            await using(var reopened=new App(a))await reopened.Check("rescue after loss",false);
            Console.WriteLine("CASE old-missing both reopens retained ID with noSuchAttachment");
        } finally { File.Move(held,asset); }
        await using(var recovered=new App(a))await recovered.Check("rescue after loss");
        Console.WriteLine("CASE old-missing restoring original file makes the exact bytes readable again");
        var primary=Path.Combine(a,"state.aesgcm");
        var bad=Encoding.UTF8.GetBytes("only the synthetic test archive");
        var textAfterDamage="主檔中途毀損後的最後輸入 ☕";
        Stopwatch closing;
        await using(var open=new App(a)) {
            await open.Check("rescue after loss");
            Need(File.Exists(primary),"synthetic primary must already exist");
            File.WriteAllBytes(primary,bad);
            closing=await open.Edit(textAfterDamage);
            Need(File.ReadAllBytes(primary).SequenceEqual(bad),"edit must still be pending");
        }
        long closed=closing.ElapsedMilliseconds;
        Need(!File.ReadAllBytes(primary).SequenceEqual(bad),"quit must recover the file");
        await using(var reopened=new App(a))await reopened.Check(textAfterDamage);
        Console.WriteLine("CASE loaded, damaged primary, edited, quit, reopened with draft, message and original attachment bytes elapsed_ms="+closed);
        Case.Delete(recursive:true);
        Console.WriteLine("VERIFIED two edits, quick+delayed imports, manual+automatic backups, restarts, topic, attachment ID+bytes, interrupted body and flags");
    }
}
