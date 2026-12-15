# MCP server for AI agents

`https://nuclear-directory.org/mcp` (#1058) answers an AI agent's questions
about the US nuclear supply chain from the published
[open dataset](https://nuclear-directory.org/data). It's read-only and needs
no account or key.

## Connect

In Claude, add a custom connector with the address above. In Claude Code:

```bash
claude mcp add --transport http nuclear-directory https://nuclear-directory.org/mcp
```

Any MCP client that speaks Streamable HTTP can use it. The server is
stateless: POST only, no session, no cookie.

## Questions to try

- Which nuclear plants in Illinois are operating, and who owns them?
- Which states have the most operating nuclear capacity?
- What does the directory know about TerraPower and who it works with?

## Tools

| Tool | Inputs | Answers |
|---|---|---|
| `search_companies` | `query`, `bucket`, `role`, `technology`, `hq_state`, `limit` (20, at most 50); at least one of the first five | Matching companies |
| `get_company` | `slug`, `link_type`, `offset` | Every field, its links both ways (20 at a time) and their sources |
| `list_facilities` | `state`, `status`, `facility_type`, `reactor_type`, `level`, `limit` (25, at most 100) | Plants and sites, or reactors |
| `get_facility` | `slug` | Every field, a site's units, linked companies and sources |
| `get_summary` | `group_by`: `state`, `status`, `facility_type`, `reactor_type` or `bucket` | Counts, with operating capacity in net summer MW |

Field names are the dataset's: see its
[data dictionary](https://github.com/tosinoladokun/nuclear-directory-data/blob/main/DATA-DICTIONARY.md).
`total` says how many records match when a list is cut short. In
`get_company` and `get_facility`, each fact's `source_ids` point into
`sources`, and every one of them is in the same answer. A record cited by
more than 20 documents lists 20 and gives `total_sources`. When `get_company`
has more links, `next_offset` is where to go on.

## Answers

- Every answer names its release (`version`, `released_on`, `doi`) and carries the
  credit line "Nuclear Directory, nuclear-directory.org, CC BY 4.0". Records
  carry their page's `url`.
- Answers come from the newest published release, so they can be up to a
  month behind the website. A new release is picked up within an hour.

## Limits

- 60 requests a minute from one IP address; above that, `429` with
  `Retry-After: 60`.
- A request body of at most 16 KB; above that, `413`.

## If something goes wrong

| What you see | What to do |
|---|---|
| The app can't connect | Check the address ends in `/mcp`. Opening it in a browser returns an error: the server only takes POST. |
| `429` | You've passed 60 requests a minute. Wait a minute. |
| `413` | The request is over 16 KB. Ask a shorter question. |
| No matching records | The answers come from the last monthly release. Check the website, or the spelling. |
| "The dataset release can't be loaded right now" | The server couldn't fetch the release. Try again in a minute. |

Still stuck, or something is wrong in an answer: email hello@nuclear-directory.org
or [open an issue](https://github.com/tosinoladokun/nuclear-directory/issues).

## What is recorded

For each tool call: the tool's name, how many records it found, the client's
name and, for `search_companies`, the words searched, in lower case. Words
holding an email address or a phone number aren't recorded. The record holds no
IP address. See
[privacy](https://nuclear-directory.org/privacy).

## MCP Registry

The server is listed in the [MCP Registry](https://registry.modelcontextprotocol.io)
from [`server.json`](../server.json). The registry has no license field: the code
is MIT and the data CC BY 4.0. To publish a change, raise `version` there and in
`McpServer`, then:

```bash
mcp-publisher login github
```

```bash
mcp-publisher publish
```

## In the code

The tools are plain Ruby in `backend/app/models/release_data/`, so the site
can call them without MCP. The endpoint is
`backend/app/controllers/mcp_controller.rb`.
