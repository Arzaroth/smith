const shared = @import("shared.zig");
pub const command = shared.group("project", "Manage repository, organization and personal project boards.", &.{
    shared.command("project list", "", "List project boards."),
    shared.command("project view", "<project>", "Show a project by title or ID."),
    shared.command("project create", "[<title>]", "Create a project board."),
    shared.command("project edit", "<project>", "Change a project's title, description or card style."),
    shared.command("project close", "<project>...", "Close project boards."),
    shared.command("project reopen", "<project>...", "Reopen project boards."),
    shared.command("project delete", "<project>...", "Delete project boards."),
});
