const shared = @import("shared.zig");
const cmd = shared.command;
const group = shared.group;

pub const org = group("org", "Manage organizations and membership.", &.{
    @import("key.zig").org_list,
    cmd("org view", "<org>", "View an organization."),
    cmd("org create", "<org>", "Create an organization."),
    cmd("org edit", "<org>", "Edit an organization's profile or permissions."),
    cmd("org delete", "<org>", "Delete an organization."),
    shared.forgejo("org activity", "<org>", "List organization activity."),
    shared.forgejo("org visibility", "<org>", "Inspect or change the visibility of your membership."),
    group("label", "Manage organization labels.", &.{
        shared.orgLabel("label list", "<org>", "List labels."),
        shared.orgLabel("label create", "<org> <name>", "Create a label."),
        shared.orgLabel("label edit", "<org> <label>", "Edit a label."),
        shared.orgLabel("label delete", "<org> <label>...", "Delete labels."),
    }),
    group("member", "Manage organization members.", &.{
        cmd("org member list", "<org>", "List organization members."),
        cmd("org member publicize", "<org> <user>", "Make a membership public."),
        cmd("org member conceal", "<org> <user>", "Make a membership private."),
        cmd("org member remove", "<org> <user>", "Remove a member."),
    }),
});

pub const team = group("team", "Manage organization teams.", &.{
    cmd("team list", "<org>", "List teams."),
    cmd("team view", "<org/team>", "Show a team's permissions."),
    cmd("team create", "<org> [<team>]", "Create a team."),
    cmd("team edit", "<org/team>", "Change a team or its permissions."),
    cmd("team delete", "<org/team>", "Delete a team."),
    group("member", "Manage team membership.", &.{
        cmd("team member list", "<org/team>", "List members."),
        cmd("team member add", "<org/team> <user>...", "Add members."),
        cmd("team member remove", "<org/team> <user>...", "Remove members."),
    }),
    group("repo", "Manage team access to repositories.", &.{
        cmd("team repo list", "<org/team>", "List repositories."),
        cmd("team repo add", "<org/team> <repo>...", "Grant access."),
        cmd("team repo remove", "<org/team> <repo>...", "Revoke access."),
    }),
});

pub const admin = group("admin", "Administer the Forgejo instance.", &.{
    group("user", "Manage accounts.", &.{
        cmd("admin user list", "", "Find accounts."),
        cmd("admin user view", "<user>", "Show an account."),
        cmd("admin user create", "[<user>]", "Create an account."),
        cmd("admin user edit", "<user>", "Change an account. Use --flag=false to revoke permissions."),
        cmd("admin user rename", "<user> <new-name>", "Rename an account."),
        cmd("admin user delete", "<user>", "Delete an account."),
        group("key", "Manage a user's SSH keys.", &.{
            cmd("admin user key create", "<user> [<file>]", "Add a public key."),
            cmd("admin user key delete", "<user> <id>", "Remove a public key."),
        }),
    }),
    group("org", "Administer organizations.", &.{
        cmd("admin org list", "", "List all organizations."),
        cmd("admin org create", "<org>", "Create an organization for another account."),
    }),
    group("cron", "Manage scheduled tasks.", &.{
        cmd("admin cron list", "", "List scheduled tasks."),
        cmd("admin cron run", "<task>", "Run a task now."),
    }),
    group("email", "Inspect registered email addresses.", &.{
        cmd("admin email list", "", "Find registered email addresses."),
    }),
});
