# Architecture Decision Records

Significant or hard-to-reverse decisions for tp-quicken-mcp. Number files sequentially
(`NNNN-kebab-title.md`), never renumber, and supersede rather than edit accepted decisions.

| # | Title | Status |
|---|---|---|
| [0001](0001-native-read-only-quicken-mcp-v1.md) | Native, read-only Quicken for Mac MCP server in Zig (v1) | Accepted (amended) |
| [0002](0002-audit-log-of-tool-calls.md) | Keep a local audit log of every tool call | Accepted |

## Template

```markdown
# N. Title

- **Date:** YYYY-MM-DD
- **Status:** Proposed | Accepted | Superseded by [NNNN](NNNN-....md)

## Context
What forces are at play, and why a decision is needed.

## Decision
What we will do.

## Consequences
What becomes easier or harder as a result.

## Alternatives considered
Options rejected, and why.
```
