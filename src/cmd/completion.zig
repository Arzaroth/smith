const std = @import("std");
const Writer = std.Io.Writer;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");

pub const command: cli.Command = .{
    .name = "completion",
    .summary = "Print a shell completion script for bash, zsh, fish or PowerShell.",
    .usage = "<bash|zsh|fish|powershell>",
    .min_args = 1,
    .max_args = 1,
    .run = run,
};

fn run(ctx: *Ctx, args: *const cli.Args) !u8 {
    return generate(ctx, args.arg(0).?, true);
}

pub fn generate(ctx: *Ctx, shell: []const u8, descriptions: bool) !u8 {
    const gh = &@import("../app.zig").root;
    const glab = try @import("../glab/glab.zig").commandTree(ctx);
    const trees: Trees = if (ctx.mode == .glab)
        .{ .default = &glab, .other = gh, .alternate = "gh" }
    else
        .{ .default = gh, .other = &glab, .alternate = "glab" };
    if (std.mem.eql(u8, shell, "bash")) {
        try bash(ctx.out, trees);
    } else if (std.mem.eql(u8, shell, "zsh")) {
        try ctx.out.writeAll("#compdef smith\nautoload -U +X bashcompinit && bashcompinit\n");
        try bash(ctx.out, trees);
    } else if (std.mem.eql(u8, shell, "fish")) {
        try fish(ctx.out, trees, descriptions);
    } else if (std.mem.eql(u8, shell, "powershell")) {
        var commands: std.ArrayList(surface.Command) = .empty;
        try collect(ctx.alloc, trees.default, "", &commands);
        try @import("../shim/completion.zig").nativePowerShell(ctx.out, &commands.items[0], &.{
            .version = @import("../app.zig").version,
            .commands = commands.items[1..],
        });
    } else return ctx.fail("unsupported shell \"{s}\"; use bash, zsh, fish or PowerShell", .{shell});
    return 0;
}

const Visit = *const fn (w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void;

fn walk(w: *Writer, buf: []u8, len: usize, cmd: *const cli.Command, visit: Visit) Writer.Error!void {
    try visit(w, buf[0..len], cmd);
    for (cmd.subs) |*sub| {
        var n = len;
        buf[n] = ' ';
        n += 1;
        @memcpy(buf[n..][0..sub.name.len], sub.name);
        n += sub.name.len;
        try walk(w, buf, n, sub, visit);
    }
}

const Trees = struct {
    default: *const cli.Command,
    other: *const cli.Command,
    alternate: []const u8,

    fn emit(t: Trees, w: *Writer, prefix: []const u8, visit: Visit) !void {
        var buf: [256]u8 = undefined;
        @memcpy(buf[0..prefix.len], prefix);
        try walk(w, &buf, prefix.len, t.default, visit);
        const key = try std.fmt.bufPrint(&buf, "{s}@{s}", .{ prefix, t.alternate });
        try walk(w, &buf, key.len, t.other, visit);
    }
};

fn bash(w: *Writer, trees: Trees) !void {
    try w.writeAll("typeset -gA _smith_subs _smith_flags _smith_values\n");
    try trees.emit(w, "smith", bashEntry);
    try w.print("_smith_alternate={s}\n", .{trees.alternate});
    try w.writeAll(
        \\_smith() {
        \\    local cur=${COMP_WORDS[COMP_CWORD]} key=smith w i=1 mode=
        \\    case ${COMP_WORDS[1]} in
        \\        --mode)
        \\            i=2
        \\            [[ ${COMP_WORDS[2]} == "=" ]] && i=3
        \\            if (( COMP_CWORD == i )); then
        \\                COMPREPLY=($(compgen -W "gh glab" -- "$cur"))
        \\                return
        \\            fi
        \\            mode=${COMP_WORDS[i]}
        \\            ((i++)) ;;
        \\        --mode=*) mode=${COMP_WORDS[1]#--mode=}; i=2 ;;
        \\    esac
        \\    [[ $mode == "$_smith_alternate" ]] && key="smith@$mode"
        \\    for ((; i < COMP_CWORD; i++)); do
        \\        w=${COMP_WORDS[i]}
        \\        if [[ $w == -* ]]; then
        \\            if [[ ${_smith_values["$key"]-} == *" $w "* ]]; then
        \\                ((i++))
        \\                [[ ${COMP_WORDS[i]} == "=" ]] && ((i++))
        \\            fi
        \\            continue
        \\        fi
        \\        [[ -n ${_smith_flags["$key $w"]+x} ]] || break
        \\        key="$key $w"
        \\    done
        \\    if [[ $cur == -* ]]; then
        \\        COMPREPLY=($(compgen -W "${_smith_flags["$key"]} --help" -- "$cur"))
        \\    else
        \\        COMPREPLY=($(compgen -W "${_smith_subs["$key"]}" -- "$cur"))
        \\    fi
        \\}
        \\complete -o default -F _smith smith
        \\
    );
}

fn bashEntry(w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void {
    try w.print("_smith_subs[\"{s}\"]=\"", .{path});
    for (cmd.subs, 0..) |s, i| try w.print("{s}{s}", .{ if (i > 0) " " else "", s.name });
    try w.print("\"\n_smith_flags[\"{s}\"]=\"", .{path});
    var first = true;
    for ([_][]const cli.Flag{ cmd.flags, cli.implicitFlags(cmd) }) |group| for (group) |f| {
        try w.print("{s}--{s}", .{ if (first) "" else " ", f.long });
        if (f.short) |s| try w.print(" -{c}", .{s});
        first = false;
    };
    try w.writeAll("\"\n");
    if (cmd.subs.len == 0) return;
    try w.print("_smith_values[\"{s}\"]=\" ", .{path});
    for (cmd.flags) |f| {
        if (f.value == null) continue;
        try w.print("--{s} ", .{f.long});
        if (f.short) |short| try w.print("-{c} ", .{short});
    }
    try w.writeAll("\"\n");
}

fn fish(w: *Writer, trees: Trees, descriptions: bool) !void {
    try w.print("set -g __smith_alternate {s}\n", .{trees.alternate});
    try w.writeAll(
        \\function __smith_path
        \\    set -l known
    );
    try trees.emit(w, "", fishKnown);
    try w.writeAll("\n    set -l valued");
    try trees.emit(w, "", fishValues);
    try w.writeAll(
        \\
        \\    set -l toks (commandline -opc)
        \\    set -e toks[1]
        \\    set -l path ""
        \\    set -l mode ""
        \\    if test "$toks[1]" = --mode
        \\        set mode $toks[2]
        \\        set -e toks[1..2]
        \\    else if string match -q -- '--mode=*' "$toks[1]"
        \\        set mode (string replace -- '--mode=' '' "$toks[1]")
        \\        set -e toks[1]
        \\    end
        \\    if test "$mode" = "$__smith_alternate"
        \\        set path "@$mode"
        \\    end
        \\    set -l skip 0
        \\    for t in $toks
        \\        if test $skip = 1
        \\            set skip 0
        \\            continue
        \\        end
        \\        if string match -q -- '-*' $t
        \\            contains -- "$path:$t" $valued; and set skip 1
        \\            continue
        \\        end
        \\        set -l next (string trim -- "$path $t")
        \\        contains -- $next $known; or break
        \\        set path $next
        \\    end
        \\    echo $path
        \\end
        \\complete -c smith -f
        \\
    );
    try trees.emit(w, "", if (descriptions) fishEntry else fishBare);
}

fn trimPath(path: []const u8) []const u8 {
    return std.mem.trim(u8, path, " ");
}

fn fishValues(w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void {
    if (cmd.subs.len == 0) return;
    const p = trimPath(path);
    for (cmd.flags) |f| {
        if (f.value == null) continue;
        try w.print(" \"{s}:--{s}\"", .{ p, f.long });
        if (f.short) |short| try w.print(" \"{s}:-{c}\"", .{ p, short });
    }
}

fn fishKnown(w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void {
    _ = cmd;
    if (trimPath(path).len > 0) try w.print(" \"{s}\"", .{trimPath(path)});
}

fn fishEntry(w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void {
    return fishOptions(w, path, cmd, true);
}

fn fishBare(w: *Writer, path: []const u8, cmd: *const cli.Command) Writer.Error!void {
    return fishOptions(w, path, cmd, false);
}

fn fishOptions(w: *Writer, path: []const u8, cmd: *const cli.Command, descriptions: bool) Writer.Error!void {
    const p = trimPath(path);
    for (cmd.subs) |s| {
        try w.print("complete -c smith -n 'test \"$(__smith_path)\" = \"{s}\"' -a {s}", .{ p, s.name });
        try fishDescription(w, if (descriptions) s.summary else null);
    }
    for ([_][]const cli.Flag{ cmd.flags, cli.implicitFlags(cmd) }) |group| for (group) |f| {
        try w.print("complete -c smith -n 'test \"$(__smith_path)\" = \"{s}\"' -l {s}", .{ p, f.long });
        if (f.short) |s| try w.print(" -s {c}", .{s});
        if (f.value != null) try w.writeAll(" -r");
        if (std.mem.eql(u8, f.long, "mode")) try w.writeAll(" -a 'gh glab'");
        try fishDescription(w, if (descriptions) f.help else null);
    };
}

fn fishDescription(w: *Writer, description: ?[]const u8) !void {
    if (description) |value| {
        try w.writeAll(" -d '");
        try fishQuoted(w, value);
        try w.writeByte(39);
    }
    try w.writeByte('\n');
}

fn fishQuoted(w: *Writer, s: []const u8) !void {
    for (s) |c| {
        if (c == '\'' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
}

const surface = @import("../shim/surface.zig");

fn collect(alloc: std.mem.Allocator, cmd: *const cli.Command, parent: []const u8, commands: *std.ArrayList(surface.Command)) !void {
    const path = if (parent.len == 0) cmd.name else try std.fmt.allocPrint(alloc, "{s} {s}", .{ parent, cmd.name });
    var flags: std.ArrayList(surface.Flag) = .empty;
    for ([_][]const cli.Flag{ cmd.flags, cli.implicitFlags(cmd) }) |group| for (group) |f| {
        try flags.append(alloc, .{ .long = f.long, .short = f.short, .kind = if (f.value == null) .none else .value });
    };
    const root = commands.items.len == 0;
    try commands.append(alloc, .{ .path = path, .flags = flags.items });
    for (cmd.subs) |*sub| try collect(alloc, sub, if (root) "" else path, commands);
}
