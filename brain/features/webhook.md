# Webhooks

`smith webhook` supports list, view, create, edit, delete, test.

Use the [runner scopes](runner.md) for `/hooks` and `/hooks/{id}`.
A test delivery is repository-only. Create accepts the URL, `--type`,
`--events`, `--branch-filter`, repeated `--config` and `--secret-file`.
A signing secret can only be set on creation. Deletion requires confirmation.

Native view can show a full destination URL. gt masks it by default and
takes `--reveal-url` for a single webhook. Dry runs mask all URL values
because the path itself can authorize delivery.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/webhook.zig`
- `src/webhook.zig`
- `src/shim/gt_webhook.zig`
