namespace AIROOMCore;

internal static class CommandRoomTaskRecords
{
    internal static IEnumerable<CommandRoomTask> Read(CommandRoomSetupRecord room) =>
        room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>);
    internal static CommandRoomSetupRecord Replace(CommandRoomSetupRecord room, CommandRoomTask task) =>
        room with { Tasks = room.Tasks.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(raw).Id == task.Id
            ? CommandRoomProtocol.ToRecord(task) : raw).ToArray() };
}
