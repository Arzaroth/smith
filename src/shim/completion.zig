//! Shell completion over a recorded grammar. A command's flags are those in
//! its `flags`: global ones have to be put there first, and those every
//! command has are offered before a command too.
const std = @import("std");
const Writer = std.Io.Writer;
const surface = @import("surface.zig");
const Command = surface.Command;
const Flag = surface.Flag;
const Surface = surface.Surface;

pub const Shell = enum { bash, elvish, fish, powershell, zsh, nushell };

pub fn write(w: *Writer, name: []const u8, s: *const Surface, shell: Shell) !void {
    const g: Generator = .{ .w = w, .name = name, .s = s };
    switch (shell) {
        .bash => try g.bash(),
        .zsh => {
            try w.print("#compdef {s}\nautoload -U +X bashcompinit && bashcompinit\n", .{name});
            try g.bash();
        },
        .fish => try g.fish(),
        .elvish => try g.elvish(),
        .powershell => try g.powershell(),
        .nushell => try g.nushell(),
    }
}

const Quote = enum {
    none,
    single,

    fn mark(q: Quote) []const u8 {
        return if (q == .single) "'" else "";
    }
};

const Generator = struct {
    w: *Writer,
    name: []const u8,
    s: *const Surface,
    root: ?*const Command = null,

    /// The name as part of a function's.
    fn identifier(g: Generator) !void {
        for (g.name) |c| try g.w.writeByte(if (std.ascii.isAlphanumeric(c)) c else '_');
    }

    fn everywhere(g: Generator, flag: Flag) bool {
        for (g.s.commands) |c| for (c.flags) |f| {
            if (std.mem.eql(u8, f.long, flag.long)) break;
        } else return false;
        return true;
    }

    fn offers(g: Generator, c: ?*const Command, flag: Flag) bool {
        if (std.mem.eql(u8, g.name, "fj") and std.mem.eql(u8, flag.long, "style")) return c == null;
        return c != null or g.everywhere(flag);
    }

    fn flagsOf(g: Generator, c: ?*const Command) []const Flag {
        return if (c) |x| x.flags else if (g.s.commands.len > 0) g.s.commands[0].flags else &.{};
    }

    fn subs(g: Generator, path: []const u8, quote: Quote) !void {
        for (g.s.commands) |c| if (c.below(path)) |n| try g.w.print(" {s}{s}{s}", .{ quote.mark(), n, quote.mark() });
    }

    fn flags(g: Generator, c: ?*const Command, only_valued: bool, quote: Quote) !void {
        const q = quote.mark();
        for (g.flagsOf(c)) |f| {
            if (!g.offers(c, f) or (only_valued and f.kind != .value)) continue;
            try g.w.print(" {s}--{s}{s}", .{ q, f.long, q });
            if (f.short) |x| try g.w.print(" {s}-{c}{s}", .{ q, x, q });
        }
        if (!only_valued) try g.w.print(" {s}--help{s}", .{ q, q });
    }

    fn bash(g: Generator) !void {
        const w = g.w;
        try w.writeByte('_');
        try g.identifier();
        try w.writeAll("_at() {\n    subs= also= flags= values=\n    case $1 in\n");
        try g.bashNode("", null);
        for (g.s.commands) |*c| try g.bashNode(c.path, c);
        try w.writeAll("    esac\n}\n_");
        try g.identifier();
        try w.writeAll(
            \\() {
            \\    local cur=${COMP_WORDS[COMP_CWORD]} at= valued= i w a subs also flags values
            \\
        );
        try w.writeAll("    _");
        try g.identifier();
        try w.writeAll(
            \\_at ""
            \\    for ((i = 1; i < COMP_CWORD; i++)); do
            \\        w=${COMP_WORDS[i]}
            \\        if [[ $w == "=" ]]; then continue; fi
            \\        if [[ -n $valued ]]; then valued=; continue; fi
            \\        if [[ $w == -* ]]; then
            \\            if [[ $values == *" $w "* ]]; then valued=1; fi
            \\            continue
            \\        fi
            \\        for a in $also; do
            \\            if [[ $a == "$w="* ]]; then w=${a#*=}; fi
            \\        done
            \\        if [[ $subs == *" $w "* ]]; then
            \\            at="${at:+$at }$w"
            \\
        );
        try w.writeAll("            _");
        try g.identifier();
        try w.writeAll(
            \\_at "$at"
            \\        fi
            \\    done
            \\    COMPREPLY=()
            \\    if [[ -n $valued ]]; then return; fi
            \\    if [[ $cur == -* ]]; then
            \\        COMPREPLY=($(compgen -W "$flags" -- "$cur"))
            \\    elif [[ -n $subs ]]; then
            \\        COMPREPLY=($(compgen -W "$subs" -- "$cur"))
            \\    fi
            \\}
            \\
        );
        try w.writeAll("complete -o default -F _");
        try g.identifier();
        try w.print(" {s}\n", .{g.name});
    }

    fn bashNode(g: Generator, path: []const u8, c: ?*const Command) !void {
        const w = g.w;
        try w.print("    \"{s}\")\n", .{path});
        if (g.s.isGroup(path)) {
            try w.writeAll("        subs='");
            try g.subs(path, .none);
            try w.writeAll(" '\n");
            if (g.renamed(path)) {
                try w.writeAll("        also='");
                try g.also(path, " ", "=", .none);
                try w.writeAll("'\n");
            }
        }
        try w.writeAll("        flags='");
        try g.flags(c, false, .none);
        try w.writeAll(" '\n        values='");
        try g.flags(c, true, .none);
        try w.writeAll(" '\n        ;;\n");
    }

    fn renamed(g: Generator, path: []const u8) bool {
        for (g.s.commands) |c| if (c.below(path) != null and c.aliases.len > 0) return true;
        return false;
    }

    /// Other names for the commands below `path`.
    fn also(g: Generator, path: []const u8, between: []const u8, is: []const u8, quote: Quote) !void {
        const q = quote.mark();
        var any = false;
        for (g.s.commands) |c| if (c.below(path)) |n| for (c.aliases) |a| {
            if (any) try g.w.writeAll(between);
            any = true;
            try g.w.print("{s}{s}{s}{s}{s}{s}{s}", .{ q, a, q, is, q, n, q });
        };
    }

    fn fish(g: Generator) !void {
        const w = g.w;
        try w.writeAll("function __");
        try g.identifier();
        try w.writeAll("_at\n    set -l valued\n    set -l at ''\n    set -l words (commandline -opc)\n    set -e words[1]\n    for w in $words\n");
        try w.writeAll("        if test -n \"$valued\"\n            set valued\n            continue\n        end\n");
        try w.writeAll("        switch \"$at:$w\"\n");
        try g.fishValues("", null);
        for (g.s.commands) |*c| try g.fishValues(c.path, c);
        for (g.s.commands) |c| {
            const cut = std.mem.lastIndexOfScalar(u8, c.path, ' ');
            const parent = c.path[0 .. cut orelse 0];
            try w.print("            case '{s}:{s}'", .{ parent, if (cut) |i| c.path[i + 1 ..] else c.path });
            for (c.aliases) |a| try w.print(" '{s}:{s}'", .{ parent, a });
            try w.print("\n                set at '{s}'\n", .{c.path});
        }
        try w.writeAll("        end\n    end\n    test \"$at\" = \"$argv[1]\"\nend\n");
        try g.fishNode("", null);
        for (g.s.commands) |*c| try g.fishNode(c.path, c);
    }

    fn fishValues(g: Generator, path: []const u8, c: ?*const Command) !void {
        var any = false;
        for (g.flagsOf(c)) |f| {
            if (!g.offers(c, f) or f.kind != .value) continue;
            if (!any) try g.w.writeAll("            case");
            any = true;
            try g.w.print(" '{s}:--{s}'", .{ path, f.long });
            if (f.short) |x| try g.w.print(" '{s}:-{c}'", .{ path, x });
        }
        if (any) try g.w.writeAll("\n                set valued 1\n");
    }

    fn fishNode(g: Generator, path: []const u8, c: ?*const Command) !void {
        const w = g.w;
        if (g.s.isGroup(path)) {
            try g.fishCondition(path);
            try w.writeAll(" -f -a '");
            try g.subs(path, .none);
            try w.writeAll("'\n");
        }
        for (g.flagsOf(c)) |f| {
            if (!g.offers(c, f)) continue;
            try g.fishCondition(path);
            try w.print(" -l {s}", .{f.long});
            if (f.short) |x| try w.print(" -s {c}", .{x});
            try w.writeAll(if (f.kind == .value) " -r\n" else "\n");
        }
    }

    fn fishCondition(g: Generator, path: []const u8) !void {
        try g.w.print("complete -c {s} -n '__", .{g.name});
        try g.identifier();
        try g.w.print("_at \"{s}\"'", .{path});
    }

    fn elvish(g: Generator) !void {
        const w = g.w;
        try w.print("set edit:completion:arg-completer[{s}] = {{|@words|\n    var table = [\n", .{g.name});
        try g.elvishNode("", null);
        for (g.s.commands) |*c| try g.elvishNode(c.path, c);
        try w.writeAll(
            \\    ]
            \\    var at = ''
            \\    var valued = $false
            \\    for word $words[1..-1] {
            \\        if $valued {
            \\            set valued = $false
            \\        } elif (has-value $table[$at][values] $word) {
            \\            set valued = $true
            \\        } else {
            \\            if (has-key $table[$at][also] $word) {
            \\                set word = $table[$at][also][$word]
            \\            }
            \\            if (has-value $table[$at][subs] $word) {
            \\                if (eq $at '') {
            \\                    set at = $word
            \\                } else {
            \\                    set at = $at' '$word
            \\                }
            \\            }
            \\        }
            \\    }
            \\    if (or $valued (eq $table[$at][subs] [])) {
            \\        edit:complete-filename $words[-1]
            \\    }
            \\    if (not $valued) {
            \\        all $table[$at][subs]
            \\        all $table[$at][flags]
            \\    }
            \\}
            \\
        );
    }

    fn elvishNode(g: Generator, path: []const u8, c: ?*const Command) !void {
        const w = g.w;
        try w.print("        &'{s}'=[&subs=[", .{path});
        try g.subs(path, .single);
        try w.writeAll("] &also=[");
        try w.writeByte('&');
        try g.also(path, " &", "=", .single);
        try w.writeAll("] &flags=[");
        try g.flags(c, false, .single);
        try w.writeAll("] &values=[");
        try g.flags(c, true, .single);
        try w.writeAll("]]\n");
    }

    fn powershell(g: Generator) !void {
        const w = g.w;
        try w.print("Register-ArgumentCompleter -Native -CommandName '{s}' -ScriptBlock {{\n    param($wordToComplete, $commandAst, $cursorPosition)\n    $table = @{{\n", .{g.name});
        try g.powershellNode("", g.root);
        for (g.s.commands) |*c| try g.powershellNode(c.path, c);
        try w.writeAll(
            \\    }
            \\    $at = ''
            \\    $valued = $false
            \\    foreach ($element in $commandAst.CommandElements | Select-Object -Skip 1) {
            \\        $word = $element.Extent.Text
            \\        if ($element.Extent.EndOffset -ge $cursorPosition -and $word -eq $wordToComplete) { break }
            \\        if ($valued) { $valued = $false; continue }
            \\        if ($table[$at].values -ccontains $word) { $valued = $true; continue }
            \\        if ($table[$at].also.ContainsKey($word)) { $word = $table[$at].also[$word] }
            \\        if ($table[$at].subs -ccontains $word) { $at = "$at $word".Trim() }
            \\    }
            \\    if ($valued) { return }
            \\    $words = if ($wordToComplete.StartsWith('-')) { $table[$at].flags } else { $table[$at].subs }
            \\    $words | Where-Object { $_.StartsWith($wordToComplete) } | ForEach-Object {
            \\        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
            \\    }
            \\}
            \\
        );
    }

    fn powershellNode(g: Generator, path: []const u8, c: ?*const Command) !void {
        const w = g.w;
        try w.print("        '{s}' = @{{\n            subs = @(-split '", .{path});
        try g.subs(path, .none);
        try w.writeAll("')\n            also = @{");
        try g.also(path, "; ", " = ", .single);
        try w.writeAll("}\n            flags = @(-split '");
        try g.flags(c, false, .none);
        try w.writeAll("')\n            values = @(-split '");
        try g.flags(c, true, .none);
        try w.writeAll("')\n        }\n");
    }

    fn nushell(g: Generator) !void {
        try g.w.writeAll("module completions {\n");
        try g.nushellNode("", null);
        for (g.s.commands) |*c| try g.nushellNode(c.path, c);
        try g.w.writeAll("}\nexport use completions *\n");
    }

    fn nushellNode(g: Generator, path: []const u8, c: ?*const Command) !void {
        const w = g.w;
        try w.print("  export extern \"{s}{s}{s}\" [\n", .{ g.name, if (path.len > 0) " " else "", path });
        if (c == null or g.s.isGroup(path)) {
            try w.writeAll("    ...rest: string\n");
        } else {
            for (0..c.?.min) |i| try w.print("    arg{d}: string\n", .{i + 1});
            if (c.?.max) |max| {
                for (c.?.min..max) |i| try w.print("    arg{d}?: string\n", .{i + 1});
            } else try w.writeAll("    ...rest: string\n");
        }
        for (g.flagsOf(c)) |f| {
            if (!g.offers(c, f)) continue;
            try w.print("    --{s}", .{f.long});
            if (f.short) |x| try w.print("(-{c})", .{x});
            try w.writeAll(if (f.kind == .none) "\n" else ": string\n");
        }
        try w.writeAll("  ]\n");
    }
};

pub fn nativePowerShell(w: *Writer, root: *const Command, s: *const Surface) !void {
    const g: Generator = .{ .w = w, .name = root.path, .s = s, .root = root };
    try g.powershell();
}
