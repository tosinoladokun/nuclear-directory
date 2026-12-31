# Nuclear Directory design system

Read this before building or changing any view. It holds the rules; the code lives in:

| What | Where |
|---|---|
| Tokens (color, spacing, radius, fonts, type styles) | `backend/app/assets/tailwind/design_system/tokens.css` |
| Component classes (`nd-*`) | `backend/app/assets/tailwind/design_system/components.css` |
| Icons (Phosphor, regular + bold) | `backend/app/assets/images/icons/phosphor/` and the `icon` helper (`backend/app/helpers/icon_helper.rb`) |
| Every component rendered with real markup | `/design` in development (`backend/app/views/design_system/show.html.erb`) |
| Visual reference with previews, light and dark | [Nuclear Directory design system](https://claude.ai/artifact/B1sv8wvTQTYiaKe2op1nP2) (private; ask Tosin for access) |

## Using it in Rails

- **Start from `/design`.** Copy a component's markup from `show.html.erb`, then swap in real data. Don't restyle a component inline; change `components.css` so every screen gets the fix.
- **Colors** are Tailwind utilities named after the tokens: `bg-paper`, `bg-paper-raised`, `bg-paper-sunken`, `border-rule`, `border-control`, `text-ink`, `text-ink-muted`, `bg-inverse`, `text-on-inverse`, `text-critical`. In CSS, use the raw variables: `var(--nd-paper)`, `var(--nd-ink)` and so on. Never write a hex value or a Tailwind palette color (`gray-500`, `black`) in a view. Dark mode comes for free from the variables.
- **Type** uses the `type-*` utilities, never hand-built size, weight and family: `type-display`, `type-numeral` (the 404 page's numeral only), `type-title-lg`, `type-title-md`, `type-body`, `type-body-strong`, `type-ui`, `type-small`, `type-label`, `type-data`, `type-data-sm`.
- **Spacing:** Tailwind's default scale is already 4px-based, so `gap-2` is `space-2` (8px), `p-4` is `space-4` (16px), `gap-6`, `p-8`, `py-12`, `gap-16` likewise. Stick to 1, 2, 3, 4, 6, 8, 12 and 16. Page width: `max-w-content`; running text: `max-w-prose`.
- **Radius:** `rounded-sm` (3px) for controls and chips, `rounded-md` (6px) for cards and panels, none for tables and banners.
- **Icons:** `<%= icon("flag") %>`, `<%= icon("graph", weight: :bold) %>`, `<%= icon("check", size: 12, label: "Verified") %>`. Sizes are 12, 16, 20 or 24. Pass `label:` only when the icon carries meaning without a word next to it (rare). To add an icon, copy both weights from Phosphor 2.1.1 into the two folders under the same name.
- **Footer (`nd-footer`):** one centred row of seven links on every page, in order: All companies, About, Our data, What's new, Add a company (the correction form with the subject filled in, nofollow), Privacy, Contact. No columns, tagline or counts.
- **Component classes:** `nd-btn` (Button; disabled: 45% opacity, not-allowed cursor, and say why next to it, linked with `aria-describedby`), `nd-search` (SearchField), `nd-select` (a filter dropdown), `nd-table` (DirectoryTable), `nd-badge` (VerificationBadge), `nd-conf` (ConfidenceMeter), `nd-src` (SourceChip), `nd-profile` (ProfileHeader), `nd-overview` (OverviewPanel), `nd-bucket--<slug>` (a bucket's accent and tint, from `--nd-cat-<slug>` tokens; Plants and sites has none) and `nd-bucketchip` (a bucket on a company page), `nd-notice` (EmptyState: one line and an action, used by the `empty_state` partial), `nd-mono` (organization initials), `nd-tag` (role and technology tags), `nd-footer` (site footer), `nd-prose` (short fixed pages such as Privacy: a narrow column of headed sections), `nd-code` (a literal block, such as a user agent or robots.txt lines). The admin (#86, behind sign-in) adds `nd-flash` (a 1px ink box; an alert adds `warning-circle` and bold text, like `nd-alert`), `nd-check` (checkbox; fields use the shared `nd-field` + `nd-input` from the corrections form, with `type-input`, 16px on phones), `nd-item` (the edit page) and `nd-kv` (a fact's values; stacked on phones). Admin v2 (#201, [canvas A](https://claude.ai/artifact/QTY5TbdsJTjbH5msHmx3LH)) adds `nd-shell` (the left nav of stages with counts, folded behind Menu on phones), `nd-tiles` + `nd-tile` (stage counts; `--ink` for the one to act on), `nd-numtable` (a table of counts), `nd-fchips` + `nd-fchip` (filter chips with counts), `nd-waits` + `nd-wait` (one waiting item: label, subject, value, buttons, details), `nd-split`, `nd-factcard`, `nd-panel` and `nd-fold` (the fact page), and `nd-btn--outline` and `nd-btn--danger`. Its corners are square and its controls 44px, as drawn. Its type utilities are `type-admin-h1`, `type-admin-h2`, `type-count` (Libertinus Serif beside a heading), `type-kicker`, `type-tile`, `type-tile-sm`, `type-subject`, `type-change` and `type-cell-num`; they're for the admin only. They set layout only; type comes from the `type-*` utilities. Sources by category (#166) adds `nd-seg` (a two-part switch between views, a link each, full width on phones), `nd-flag` (a `critical` line with a diamond mark: a category with no live source) and `nd-cov` (one folded row per category, its sources inside).
- **Shared partials** (`backend/app/views/shared/`): build public pages from these instead of copying markup. `site_header`, `category_pills`, `category_boxes`, `company_row`, `plant_row`, `profile_header`, `fact_row`, `source_chip`, `sources_list`, `confidence`, `verified_badge`, `overview_panel`, `missing_fields` ("Not verified yet"), `empty_state`, `site_footer`. Each one leaves out a field that's empty rather than showing a placeholder. `/design` renders each with mock records, with its optional fields filled and again with them empty. Wording (relationship verbs, plant types and statuses, role names, confidence words) lives in `DirectoryHelper`; the buckets and Plants and sites live in `Category`, bucket membership in `Bucket`, tag pages in `Tag`.
- **Public pages show verified facts only.** Pending and rejected badges belong to the maintainer queue.

Token names below (`paper`, `ink-muted`, `space-4`, `radius-sm`, ...) are the same names as the utilities and `--nd-*` variables above.

## The 25 Oct system (approved; specs #556 to #561)

**Every public page moves to one system, approved by Tosin on 25 and 26 Oct.** Where an older line below disagrees, this section wins; the page entries below are updated where they changed. The boards are private ("Nuclear Directory" design system, and the canvases named in each spec; ask Tosin for access). Each spec stands on its own.

| Spec | What |
|---|---|
| #558 | Shared components, built once: Row, chip family, Page head, Index, Glance panel, Status mark, Section head, Toolbar, Quiet line, and the location helper |
| #559 | `short_description` on companies (40 characters), written by Data Quality. Build before #560 |
| #560 | Category, technology and All companies pages |
| #556 | Company page |
| #557 | Plant page |
| #561 | Connections map final look (restyles the #400 branch) |

Build order: #558, #559, #560, then #556, #557, #561. Homepage: no change (kept as live, 25 Oct).

### Rules
- **Desktop shows what phones show, nothing more** (Tosin, 25 Oct). The layout may differ; the content may not. No desktop-only panels.
- **Sections are told apart by space and type, never a line.** Section titles 29px (25px on phones), 64px between sections on desktop, 40px on phones. Rows inside a list panel are the one place with a 1px `rule` line between them.
- **One surface:** `paper-raised` with 10px corners and no border, for the key facts panel and for list panels. Everything else sits on `paper`.
- **Category colour is on the icon only** (Tosin, 28 Dec). `--nd-cat-<slug>` colours the category's icon, never text, a fill or an edge, and every tint is `paper-sunken`. An icon and a name, always together, tell a category; never show the icon alone.
- **One row for every list:**
  - Companies: **name · description · location**, in three columns on desktop (name 240px, description the rest, location 170px right-aligned), three lines on phones.
  - No mark, no tags, no connection count on the row. Most connected stays as the sort.
  - Plants: site ring, name, status mark and word, type, capacity (each value with its unit), location.
- **Lists sit in a white panel of rows, with no header row** (name, description, location; the filters and rows say what each is). Filters apply as they change (no Apply button; the phone sheet keeps its "Show N results" button).
- **Short description** (#559):
  - 40 characters at most, measured to fit 330px at 14px (the phone line is the tightest place).
  - A description, not an action: "Uranium mining in Wyoming", not "Mines uranium in Wyoming".
  - Until it's written, the row shows role · specialty ("Reactor designer · SMR").
- **Locations, one way everywhere:**
  - US: "City, ST".
  - Abroad: "City, Country", with the country in full.
  - A state with no city: in full ("Georgia").
  - Never a street address or ZIP code.
  - One helper formats them all.
- **Status is a mark and a word:**

  | Status | Mark |
  |---|---|
  | Operating | filled dot |
  | Not operating, Being decommissioned | open circle |
  | Restart under NRC review | dashed |
  | Under construction | half-filled |
  | Planned | dotted grey |

- **Sources are quiet:** an opened row shows its description, the quote, the source's domain as one muted link, then "Open <company>" (#655); one source mark per row, and one quiet line at the end of a page ("13 sources · Cite this page · Report a correction"). No Verified badge, no checked date in the panel, no per-row Report a correction.
- **No lines that only say where else to look** (Tosin, 27 Dec). Don't add a helper line such as "Early-stage deals are listed under Deals and links." to a page, on screen or in screen-reader text: the section headings already say what is where. This doesn't cover source lines, form hints and errors, empty states, or text needed for accuracy, accessibility or privacy.
- **Logos on a company's own page only** (#944), to the spec under Logos. Everywhere else a company is text. Page heads align left.
- **Removals approved on 25 Oct**, as exceptions to "Nothing live is removed":
  - on profiles: "Not verified yet", the Verified badge and checked date, per-row Report a correction, boxed source numbers;
  - on list rows: the initials mark, the description sentence (replaced by the short description) and the connection count;
  - on list pages: the desktop category pills (the index replaces them) and any About panel;
  - on the map: the details card, "Show connections as a list", the flowing dots and the Notes under the map.

## What the product is

Nuclear Directory is a free, public reference to the US nuclear industry: who makes fuel, who builds and services reactors, who runs the plants, who buys the power and who funds it. Every fact links to its source. The design has one job: make that data feel as trustworthy as it is. It should read like a serious reference work, not a startup landing page.

The system is **black on white under a black band** (Tosin, 28 Dec). Ink, a gray scale and two typefaces: Libertinus Serif for titles and Public Sans for everything else. The only colours are the category icons (the icon alone, always beside its name) and `critical`, which marks errors and nothing else: form errors, and in the admin a rejected fact or a failed pipeline run.

## Principles

1. **Sources are first-class, and quiet.** Every row carries one small source mark that opens its sources, and every page ends with the quiet line: its sources, a citation, and one Report a correction (#556).
2. **Dense but calm.** Researchers want a lot on screen. Get density from type hierarchy and space, not from boxes, lines, color or icons.
3. **Neutral and credible.** No nuclear clichés: no glowing green, no radiation trefoil, no atom icons (the site icon is the one exception, see Iconography), no gradients, no hype words.
4. **One system.** Every screen is built from these tokens and components, in light and dark.

## Content fundamentals

- **Voice:** plain, factual, third person. Write like an encyclopedia entry, not marketing. "Develops fluoride salt-cooled high-temperature reactors." Not "Pioneering the future of clean energy."
- **Casing:** sentence case everywhere, including buttons and section headings ("Suggest an organization", not "Suggest An Organization"). Labels and the verbs on a map are sentence case and italic. Uppercase only in the admin's kickers.
- **Numbers:** always in `data` (tabular figures). Units after a thin space: `1,150 MWe`, `19.75% U-235`. Dates as `2026-10-09` in data contexts, "Oct 9, 2026" in prose.
- **Industry terms:** use them exactly: HALEU, SMR, offtake agreement, docket number, NRC construction permit. Don't explain them inline; link to a glossary later.
- **Relationship verbs** are fixed and always read left to right: *supplies*, *invests in*, *offtakes from*, *owns*, *operates*, *vendor for*. "Centrus Energy supplies TerraPower", never "TerraPower ← Centrus".
- **No people data.** No individual names, emails or phone numbers anywhere, including sample content.
- **No emoji.**

## Visual foundations

### Color
- Page: `paper`. Cards and panels: `paper-raised` with a `hairline` border in `rule`. Both are the same white (charcoal in dark), so a list panel is held by its row lines. Table headers, inputs, row hover and the key facts panel (square corners): `paper-sunken`.
- **The band:** `--nd-band` with `--nd-on-band` text runs behind the wordmark and search on every page (`nd-sitebar`; `nd-home__band` on home), the full width of the window. It stays black in light and dark. The search field in it is white with no visible border in light, and `paper-sunken` with a `control` border in dark (`--nd-band-field`, `--nd-band-edge`). Inside the band the focus ring is `on-band`; in the results panel, which opens on paper, it's ink again. On home it ends 28px under the search, and the content starts 28px below it (16px on phones). The signed-in admin's side menu stays on paper.
- Text: `ink` for anything a person reads first (names, values, numbers); `ink-muted` for labels, metadata and source chips. There is no third text gray. If something matters less than `ink-muted`, remove it.
- Solid fills use `inverse` with `on-inverse` text: the primary button, the verified badge, the active filter chip, the selected graph node and the profile banner. Use it at most once per region so it stays a signal.
- Control edges (inputs, checkboxes, secondary buttons) and graph edges use `control`, which holds 3:1 on every paper token. `rule` is for decoration only.
- `critical` is reserved for form errors, the rejected state in the maintainer queue, and a failed pipeline run in the admin, always next to a word.
- **State is shown by shape and words, not color.** Verified = solid `inverse` badge. Pending = dashed `control` outline. Rejected = struck-through text with the word "Rejected" in `critical`.

### Type
Two families, both under the SIL Open Font License.
- **Libertinus Serif** (`display`), 400 only, for titles: the page name (`type-page-name`), section titles (`type-section-title`, `nd-info__h`), the 404 page's large "404" (`type-numeral`, decorative, hidden from screen readers), the admin's large counts, and the wordmark. Never bold, italic or uppercase.
- **Public Sans** (`text`), 400 to 600, for everything else: names in rows, descriptions, search, buttons, labels, the footer, small headings (`title-md`) and every number. Its italic is for small labels and the verbs on a connections map.
- **Numbers** use `mono`, which is Public Sans with tabular figures: `data` and `data-sm`. Docket numbers, capacities, dates, counts and source domains.
- A page name is 54px (38px on phones, 34px under 360px) and shrinks with its length (`--chars`) to 40px (28px on phones), then wraps. It is never cut.
- Libertinus is drawn small, so its faces are scaled to 117%, and Public Sans to 97%, in `shared/_fonts`. Every size assumes that.

#### Text in a box stays on one line
Text inside a box (a card title, chip, pill, button, tab, badge, table header, map label or node name) never wraps and never hyphenates. If it doesn't fit, the type gets smaller. Long-form paragraphs (descriptions, notes, prose pages) are exempt and wrap normally. So is a chart card's question on homepage B, which may take two lines (#961).
1. **One line:** `white-space: nowrap`. Never use `hyphens: auto` anywhere in the interface, and never `overflow-wrap: anywhere` on a label.
2. **Fit to the box:** only text in a slot whose width comes from the layout, such as a card header, a grid cell or a row, sizes to fit. That slot is the size container (`container-type: inline-size`), and the formula goes on the label inside it. The text's size comes from the slot's width and the label's length, clamped between the floor and its normal size. The server sets the label's character count as `--chars`:
   `font-size: clamp(13px, calc(100cqi / (var(--chars) * 0.56)), 15px)`. The 0.56 leaves room over Public Sans's average glyph width at semibold (0.49), because a few names run wider.
   Never put `container-type` on a content-sized control (a button, chip, pill or source chip): it takes the content out of the control's width, so the control collapses. Those controls keep their normal size, stay `nowrap`, and wrap as whole items in their row (`flex-wrap: wrap` on the row). A label that's too long for a whole row falls to rule 4.
   SVG text, such as map labels and node names, can't use container units. It's fitted by measuring (`getComputedTextLength()` against its slot) and stepping the size down to the floor.
3. **Floors:**
   - 13px for names, labels and body text in a box;
   - 11px for counts and mono data;
   - 12px for map labels and node names on phones (see "Relationship map visual language").

   Fitting and the font-size check use these same floors.
4. **Below the floor:** use the record's or category's short name, if it has one (`short_name`, or the category's `short`). Home card titles never do: they are the category's full name, fixed at 17px from 1024px, 14px below, 13px under 375px, and sized to fit on one line.
5. **Last resort:** cut with an ellipsis (`overflow: hidden; text-overflow: ellipsis`), and keep the full text in `title` and the accessible name. For a label we write, like a category or a button, an ellipsis is a bug to fix with a short label. For a record's long name in a row, such as a company in a homepage card, the ellipsis is accepted (Tosin, 17 Oct).
   - **A box never clips glyphs vertically** (Tosin, 18 Oct: "X-energy" lost its descenders). It only cuts horizontally, with the ellipsis. Give the one-line element a line-height of at least 1.25 times its font size, or vertical padding that holds the font's ascenders and descenders (g, y, p, j, Q). `overflow: hidden` on a box shorter than that clips them.
6. **Checked:** a test at 1440, 1280 and 390 fails when any of these happens:
   - an HTML one-line element's `scrollWidth` is greater than its `clientWidth`. The exception is a record name that rule 5 allows to end in an ellipsis: it's marked `data-truncate`, its CSS clips on purpose, so it's checked differently. It must stay one line, keep its box inside its parent (the box's right edge doesn't pass the parent's), and carry the full name in `title` and its accessible name. A `scrollWidth` overflow on anything not marked `data-truncate` fails;
   - the text takes more than one line. Measure the text, not the element: a block or flex element (like `.nd-cat b`) reports one box even when its text wraps. Use a Range over its contents (`range.selectNodeContents(el); range.getClientRects()`) and count distinct line tops (within 4px). The fallback is the element's height compared with one computed line-height;
   - its computed font size is below the floor;
   - its glyphs are clipped vertically: the text's Range rect (`range.getBoundingClientRect()`) reaches above or below the element's clipping box, whose `overflow` isn't `visible`;
   - an SVG label (it has no layout box) overflows. The test compares the label's `getBBox()` with its slot, and with the node circles, other labels and edges near it.

   `/design` shows each component with its longest real label.

### Spacing and layout
- 4px base: `space-1` 4 · `space-2` 8 · `space-3` 12 · `space-4` 16 · `space-6` 24 · `space-8` 32 · `space-12` 48 · `space-16` 64.
- Pages max out at `content-max`; running text at `prose-max`.
- Gutters: `space-4` on phones, `space-8` on desktop.
- Tables and lists get density from `space-3` cell padding and `rule` dividers, not zebra stripes.

### Shape
- Radii stay small. `radius-0` for anything that reads as a document (tables, the banner, the graph canvas), `radius-sm` for controls and chips, `radius-md` for cards and panels. Nothing is pill-shaped except graph nodes, which are circles.
- **No shadows.** Elevation is a `hairline` border plus a step in paper tone.
- Focus: a `focus-width` ring in `focus`, offset 2px. Never removed.

### Motion
- 120ms ease-out for hover and press, 200ms for panels opening. No entrance animations, with one exception: the site icon beside the home wordmark draws its two orbits in once on load (2.25s, ease-out, both together), then holds (#909). Graph nodes settle once on load and then stay put. Respect `prefers-reduced-motion` by cutting all of it.

## Key screens

The approved high-fidelity designs are on the [Nuclear Directory Screens canvas](https://claude.ai/artifact/85Lq8zzKaeqp9wvjudHhqW) (private; ask Tosin for access). Where this table and the canvas differ, the canvas wins.

| Screen | Pattern | Reference |
|---|---|---|
| Home | One job: search. Wordmark, one large `SearchField` with instant results grouped as Companies and Plants and sites, four suggested searches, a box for each bucket with companies and Plants and sites below. No intro text. | Google, Wikipedia |
| Directory and search results | One page. Compact search in the header, the buckets with companies and Plants and sites as pills, a heading with the count, Technology/State/Sort, then a dense list of rows that link to each page. No CSV export in v1. | Global Energy Monitor tracker, Fonts In Use |
| No results | One line that names the query, with "Clear search" or "Suggest a company" | Cosmos "not on Cosmos" |
| Company page | One scrolling page, no tabs: `ProfileHeader` (initials, name, one-line description, tags), Deals and links, Plants and sites, Sources; `OverviewPanel` on the right. The black banner was dropped in the approved design. | Parallel company profiles, Wikipedia |
| Power plant page | Same layout as the company page, for a site: `ProfileHeader` (ring, name, type, status, technology), Companies (owners, operator, reactor developer, power buyers), Units as a table that becomes cards on phones, Sources; `OverviewPanel` on the right. A unit's address goes to its row on the site's page. | Global Energy Monitor wiki, Wikipedia |
| Connections map | #561 (26 Oct), restyling the #400 build: in the profile's middle column after Latest. Desktop: the record in the centre, givers on the left and receivers on the right, curved arrows from giver to receiver with the verb on the line, category squares for nodes. Phones: a tree, one branch per partner. No details card, no list toggle, no flowing dots; partner names link to their pages. The drawing, the record and its branches as one unit, is centred under the Connections heading at every width. A side with no connections takes no room. Names use the room the column has, and names in one column share one size (#995) | Memotron graph, Fibery workspace map |
| Landscape view (later) | The whole graph at once, for the home page only | Delphi |

## Information architecture

What each page type is for, in order of importance. Build and review pages against this. The canvas has the same content, with 390 and 1440 wireframes and the fold marked: [Information architecture](https://claude.ai/artifact/3dL2vxHJV5DKUaDH2G2JVn) (private; ask Tosin for access), 18 Oct.

**Who the site is for:** Analysts, journalists, investors, policy staff and job seekers researching the US nuclear industry.

**Nothing live is removed (Tosin, 18 Oct).** Every fact and section a page shows today stays on it. A change may add, reorder, move something lower or restyle it, never take it away.

**Status:** everything in this section is approved (Tosin, 18 Oct), including the five proposals: tag pages, the category definition line, Most connected as the default sort, units as rows, and "Not verified yet" moved lower. A fact marked "later, when the data exists" is approved but left out until its field or source is built.

**Sitemap:**
- **Browse:** Home → category pages (9 categories + Plants and sites) → company and plant profiles. A unit is a row on its plant page.
- **Find:** the search box on every page; the company list (`/companies`); tag pages (`/companies?tag=…`: fission, fusion, smr, microreactor, then htgr and fhr).
- **Use and fix:** the footer's pages (About, Our data, What's new, Add a company, Privacy, Contact; API, Our crawler and Disclaimer are in the About menu); The data (`/data`, coming); Report a correction (from every profile).
- **Admin (signed in):** Today (#373), Sources, Live, Removed, Where it appears, record pages, correction requests.

**Two rules from Founder (18 Oct):**
- A plant page says plainly who owns it, who operates it and whether they're the same company, in one sentence under the name.
  - **The sentence shows only what's sourced.** It's built from the signed, sourced owns and operates links, and nothing else.
    - Both sourced: "Owned by X. Operated by Y, a different company." or "Owned and operated by X."
    - Only the operator sourced: "Operated by Y." on its own. Many operating plants are like this today, until the EIA-860 owners load.
    - Only owners sourced: "Owned by X."
    - Neither sourced: no sentence.
  - **Never** write "owner unknown", and never infer an owner (for example, from the operator or a parent company).
- A reactor developer's key facts include its **licensing stage**, sourced to the NRC docket. Data Quality is defining the field.

### Home (`/`)

Start a search, or browse the industry by category. **For:** Anyone arriving from a link or a search engine; returning visitors who know what they want.

- **Questions, in order:** 1. Can I find this company or plant here? 2. What does the directory cover? 3. Which companies work in each area?
- **Sections, top to bottom:** Site icon and wordmark (the icon as tall as the name's font size, a gap of 0.28 of it, centred; the pair stays on one line down to 320); Tagline, in the band directly under the name: "A reference to the companies and facilities of the US nuclear industry." (Tosin, 28 Dec; `type-search-lg`, one line from 640px with 24px to the search box, two lines on phones); Search box (the empty, focused box opens Browse: the categories with their counts, Plants and sites last); Category cards: 9 categories + Plants and sites; the card title, with its count, is the one link to the list, underlined on hover and focus (a compact grid, 960px at most and centred: two columns from 640px, titles 17px from 1024px, 14px below and 13px under 375px, 24px between rows; an open, collapsible stack on phones, where a 44px caret button beside the title collapses the card; no chevrons, no "See all"; without JavaScript every card stays open); Footer (the one row of links, as on every page).
- **Above the fold:** at 390, wordmark, tagline, search, the first category card and the top of the second. At 1440, wordmark, tagline, search and the first two rows of cards. The page scrolls on a laptop screen (about 1157px tall at 1440×900): Tosin chose the compact grid over the old no-scroll fit (19 Oct). The last card can sit alone on its row.
- **Key facts and sources:** Count per category: published companies (plants for Plants and sites); The 3 companies per category: a new set each day at midnight Pacific, the same for every visitor (Tosin, 28 Dec, #1143), from those with a sourced description and a website, or with news in the last 90 days, longest unseen first; a category with fewer than three of those fills up from its others; Plants and sites: the 3 with the most sourced links; Cost: the cards sit behind a fragment cache keyed on the day and the latest fact update.
- **Links in:** Search engines and shared links; The wordmark on every page. **Links out:** Category pages (the card title); Company and plant profiles (card rows); Search results.
- **Keep (nothing live is removed):** Everything on today's homepage stays: wordmark, search, every category card, footer (the search suggestions were cut by Tosin on #700, 2 Nov); Tosin's homepage decisions stand (#362): no 'How we pick' link, no counts in phone card headers; Don't add a headline or marketing copy above search, beyond the tagline Tosin asked for (28 Dec).
- **Spec:** #362

### Home, version B (`/`, A/B test #909)

Half of visitors see this while the test runs (`HomeVariant`, `HOME_AB_TEST`; preview with `/?home=b`). Search first, then the industry in charts.

- **Sections, top to bottom:** Site icon and wordmark; Tagline; Search box (with Browse), as in A; "Download the data" (`download-simple` 16px, 15px text, 44px tall, centred) to `/data`; Chart cards; Footer. No category cards: Browse keeps them a tap away (Tosin approved, 25 Nov).
- **Chart cards (`nd-chart`):** one large and two small per visit. From 1024px a `2fr 1fr` grid, 24px gaps, 1280px at most: the large card on the left, the two small ones stacked on its right, each half its height. Below, one column with the large card first. A card is `paper-raised`, `radius-lg`, a `rule` hairline, 28px padding (20 on phones): the question as its title (`title-md` 20px; 17px on cards narrower than 520px, which is every small card and every card on a phone; 15px with a 22px line under 360; 14px with a 20px line on a card narrower than 240px) with a 16px `arrow-up-right` in `ink-muted` at its right, then the chart 16px under the title. A card stretched taller than its chart (the large one beside two tall small ones) keeps the spare room at the bottom. Nothing else: no subtitle, no source line, no link text, no text feeds or chip lists (Tosin, 25 Nov). The page the title opens keeps the sources. The card isn't one link, because links can't nest (#949). The title row (the question and its arrow) links to the operating plants list, underlined on hover and focus with the arrow in `ink`, like the category cards' titles. The card itself doesn't change on hover. A bar row that is one record (a plant or a company) links to its page: the whole row (name, bar and value) is one link on a subgrid. On hover it fills with `paper-sunken` (`radius-sm`); its bar stays ink. On focus it gets the standard ring. Rows we name ourselves (states), columns and split bars aren't links.
- **Titles:** always a question. The full question on every card, two lines at most on narrow cards, never cut (#961). Lines are balanced (`text-wrap: balance`), and the ↗ sits beside the first line.
- **Charts:** every chart answers its question with real marks in `cat-utilities`, and every axis is named.
  - **Ranked bars:** the category axis named above the names ("State", "Plant", "Company"), the value axis's ticks under the bars and its name with the unit under them, ending at the chart's end so a long one ("Capacity (GW, net summer)", "Reactors") never crosses the card's edge (#974), gridlines in `rule` at each tick, and the value beside each bar (`data`). Top 8. Names in `small` (15px on the large card, 13px on any card under 520px wide). A state's name keeps its whole width; a plant's or company's name may end in an ellipsis as the last resort, its full name in `title`.
  - **Columns:** the y axis named above its ticks, each column's value on top, the x labels under the columns and the x axis named under them. Size bands are labelled on the edges between columns (600, 900, 1,100, 1,300), so each label stays short on a phone. 140px tall on a small card, 240px on the large one.
  - **Split bar:** one 24px bar in parts (`cat-utilities`, `ink-muted`, `control`), then a key: swatch, name and count. No axes: the parts make the whole.
  - **Map:** the 48 contiguous states (US Census boundaries via us-atlas, simplified) in `paper-sunken` with `rule` borders, one `cat-utilities` dot per plant (plants on the same spot, like Hope Creek and Salem, share one). Only drawn when every plant has published coordinates. Hovering, tapping or focusing a dot grows it (r 7 to 9) and makes it stand out (mixed with `ink`), and shows a label just above it: the plant's name (`ui`) and its full state name under it (`small`, `ink-muted`), each on one line, on `paper-raised` with a `rule` hairline. Near the card's edges the label moves inward; with no room above, it goes below. A tap elsewhere hides it (#940). Each dot links to its plant, and so does its label, which stays open while the pointer is on it (#949). A mouse click on a dot opens the plant. On a phone the first tap (within 16px of a dot) shows the label and a second tap on the dot or the label opens the plant, because the dots are too small and too close to open on the first tap. The map is one tab stop: the arrow keys go from plant to plant, west to east, Home and End jump to the ends, and Enter opens the plant. The focused dot gets a `focus` ring drawn in the SVG (r 12, `focus-width`). A shared dot's label is a chooser: one linked name per line and the state once under them. Clicking the dot keeps it open; on a keyboard each plant is its own stop, and the focused name is `ink` and the other `ink-muted`. Without JavaScript every dot is a plain link.
- **The pool (`backend/config/home_charts.yml`, `HomeCharts`):** each card is a plain question our published facts answer completely, checked by Data Quality against an authority (EIA-860M, NRC) with the verdict and the query on #909. A question joins the pool only after that check. Adding one is an entry in the pool, its query and a test that its numbers match the source's. A chart whose facts aren't complete (a unit with no capacity, a plant with no coordinates) sits out until they are.
- **Sets:** the large card is one of the questions that can be large (today the map, power by state, the largest plants); the two small cards are any two others. Questions marked `not_with` never share a screen (the two state rankings; the two split bars). A visitor gets one set a day from a hash of their IP address, browser and the date, never stored, and a different set the next day. With no set to show, the page is A. A preview can ask for a set: `/?home=b&charts=plant_map,reactor_sizes,reactor_types`.

### Company list (`/companies`)

See every company in one list, then narrow it. **For:** People scanning the whole industry or building a shortlist.

- **Questions, in order:** 1. Who's in the directory, and how many? 2. Which ones work in a technology or a state? 3. Which are the most connected?
- **25 Oct (#560): All companies is the first entry of the category index** and uses the category page's layout below. These lines record what's live until #560 ships.
- **Sections, top to bottom:** Header: wordmark + search; Category pills (sideways scroll); Title (no count on All companies or a category list, where the side list shows it; a bare number on search, tag and filtered lists); Filters: Technology, State, Sort (one Filters button on phones); Rows: mark, name, one-line description, place, connections; Next page, only once the list passes about 200 (one list today); Footer.
- **Above the fold:** at 390, header, pills, title and count, the Filters button, the first 4 rows. At 1440, header through about 9 rows.
- **Key facts and sources:** Name; one-line description (sourced, ellipsis past one line); Headquarters as City, ST; Connection count: published, sourced links only (the same rule as the buckets, Bucket#sourced), computed for the whole list in one GROUP BY, never per row.
- **Links in:** Footer and crumbs; Category pills on every list. **Links out:** Company profiles; Category pages; Technology pages.
- **Keep (nothing live is removed):** Every row field stays: mark, name, description, place, connections; A long description stays, shown on one line with the full text in its title (DESIGN.md one-line rule); Every filter and both sorts stay.
- **Spec:** #263, #369

### Category page (`/companies?category=fuel`)

Everyone in one part of the industry (e.g. fuel and materials), most connected first. **For:** Someone who arrived from the homepage card or a search for "nuclear fuel suppliers".

- **Questions, in order:** 1. Who works in this area? 2. What does the category include? 3. Which are the biggest or most connected?
- **Sections, top to bottom (25 Oct, #560):**
  - **Desktop,** two columns:
    - **Left:** the category index (268px, sticky): All companies, then the ten categories with counts and their 16px icons. Short names where needed ("Plant operators", "Components").
    - **Right:** the page head (category square, name; no description, which stays in the meta description; no count on a category list, a bare number on search, tag and filtered lists; on Fuel and materials only, its tags under the name, words and an arrow with no icon, since each would repeat the category's: Mining, Conversion, Enrichment, Fabrication, Recycling, Isotopes, each opening its own list, Tosin, 28 Dec); the toolbar (Sort, Technology, State), applying as they change; the list in a white panel with no header row; Show N more after 24; only the plants list has a quiet line, "Add a plant".
  - **Phones:** category chips scrolled to the current one (All companies first); page head; Filters and Sort; the list panel (no header row; name, description, location on three lines); Show N more after 12; the plants list's quiet line.
  - **No About panel, on any size.**
- **Above the fold:** at 390, header, chips, title, the definition line, Filters, the first 3 rows. At 1440, header through about 8 rows.
- **Key facts and sources:** Category name and definition (Category model). Reactor developers' line keeps the model's scope: companies designing reactors or developing new nuclear plants (reactor vendors and project developers); engineering contractors sit in Services and engineering; Count; For Plants and sites: type, status, units, operating MW.
- **Links in:** Homepage cards; Type chips on profiles; Crumbs on profiles; Search engines (title: e.g. "Uranium, nuclear fuel and materials suppliers in the US"). **Links out:** Profiles; Other categories (pills).
- **Keep:** every category, the counts, every filter and both sorts (Most connected is the default on every list, counting published, sourced links only; A to Z stays as `?sort=name`; Tosin, 28 Oct, reversing the 26 Oct A-to-Z default; canonical URLs stay the bare page); the one-line definition. **Removed (approved 25 Oct):** the desktop pills (the index replaces them); on rows, the initials mark, the description sentence (the short description, #559, replaces it) and the connection count.
- **Spec:** #263, #560

### Company profile (`/companies/terrapower`)

Everything sourced about one company, and who it deals with. **For:** Someone checking a company: a journalist, an investor, a job seeker, a competitor.

- **Questions, in order:** 1. What does it do? (one line) 2. What kind of company is it? 3. Who does it deal with, and how? (owns, operates, supplies, sells power to, funds) 4. Which plants and sites is it tied to? 5. For reactor developers: how far along is licensing? 6. Where's the proof?
- **Sections, top to bottom:** Header; Breadcrumb: Nuclear Directory › Category (none for a company with no category; below 360px a category over 25 letters shows its short name, with the full name in `title`, #925); Name, one-line description with sources; Role tag row (kept). The Tidy head (#923): 12px from the breadcrumb to the name and under the name, 8px between every line after it; no "See all" link (the breadcrumb's category goes to the same list); Key facts: Type chips, Website, Ticker (a public company's "NASDAQ: NNE" on one line, linked to its SEC filings by CIK, no referral link; only with ticker, exchange and CIK on a sourced record), Also known as, Legal name, Role, Technology, Headquarters, Parent company, Licensing stage (developers); Connections map (#363); Deals and links (n); Plants and sites (n); Sources (n), ending with a "Cite this page" line; Report a correction; Similar companies (up to five, after the record's own actions); Footer.
- **Above the fold:** at 390, header, crumbs, name, description, and the first rows of key facts (Type, Website). At 1440, name and description on the left; the whole key-facts panel on the right; the top of the map.
- **Key facts and sources:** Description: from a source, numbered; Type: the company's categories (chips); Role, technology, HQ, parent: each with its source numbers; Licensing stage (reactor developers): NRC docket as the source; field defined by Data Quality; Deals and links: the five verbs, signed facts only.
- **Links in:** Lists, categories, search; Other profiles' deals and maps; Plant pages' Companies. **Links out:** Partners' profiles; Plants; Sources (external); Report a correction.
- **25 Oct (#556):**
  - **Layout:**
    - **Desktop:** a section index on the left (160px) and one middle column (header, Latest with 3 items at most, Connections map #561, Deals and links, Plants and sites, the quiet line). Key facts sit on the right in the soft white panel, value first with a small label.
    - **Phones:** no section index, and key facts come after the header.
  - **Rows:** Deals and links are one line each, with a short deal line built from deal terms ("$80M ARDP award"). One source mark per row.
  - **Logo** beside the name when the company has an approved one (Logos, #944). Otherwise there's no mark, and the head aligns left. The role tags stay under the summary.
- **Keep:** description, the role tags, key facts, Latest, Deals and links, Plants and sites, Sources (behind "N sources" in the quiet line), Cite this page, Report a correction (one, in the quiet line). **Removed (approved 25 Oct):** "Not verified yet", the Verified badge and checked date, per-row Report a correction, boxed source numbers.
- **Spec:** #363, #369, #556

### Company profile: one layout per category

Every company page shares one frame. Its first key facts and its first sections follow its category, most important first (Tosin, 18 Oct). Each category has a board on the canvas.

- **Shared by every company:**
  - crumbs; mark, name and the one-line summary with its sources; the role tag row; Type chips;
  - the always-on key facts (Website, Headquarters, Parent company, Co-owners or Joint ventures (singular when there is one), Also known as, Legal name), after the category's own;
  - the connections map (#363);
  - after the category's sections, everything live today: Deals and links (every link), Plants and sites, Sources, Report a correction ("Not verified yet" removed, 25 Oct).
  - Sources end with one line: "Cite this page: Nuclear Directory, {name}, {URL}, accessed {date}; dataset DOI {DOI}." (Founder),
- **Varies by category:** the first 2 to 3 key facts; the category's own sections after the map, and their order; each section's table columns. The category sections are ordered views of the same sourced links; Deals and links still lists every link below them, so nothing disappears; an early-stage link there shows its stage label (MOU, LOI, term sheet) so it can't read as signed.
- **Empty states, only what's sourced:**
  - A key fact with no source isn't shown: no row, never "unknown".
  - A category section with nothing sourced isn't shown.
  - The exception is the category's first section. It stays, with one muted line ("No sourced projects yet.") and a Report a correction link.
  - Never infer one fact from another.
- **A company in several categories:**
  - Its first category (the one in its crumbs) sets the layout.
  - Its other categories' sections follow, once each.
  - The key facts add each other category's first fact. Amazon: Nuclear power deals, Contracted MW, then Companies funded.
- **Plants and sites** isn't a company category; it has the plant profile. Isotopes and coolant sit inside Fuel and materials.

| Category | First key facts | Its own sections after the map, in order | Sources for its facts |
|---|---|---|---|
| Reactor developers | Technology, Licensing stage, Design approval, Fuel | Projects and sites; Licensing; Funding; Power deals; Suppliers | Technology: its technology tag, and the reactor type from its plants' units where sourced; design types (e.g. sodium-cooled fast reactor) are planned (#263); Licensing stage: the lead project's stage with the project named and dated ("Construction permit, Hermes 1, Dec 2023"), from NRC dockets (#379). The lead project is the most advanced by stage, not the earliest; Design approval: a separate fact when the NRC has certified or approved the design (standard design approval or certification), with the design name; so a company with an approved design and no site, and one with a permitted site and no certified design, read differently; Fuel: the fuel it needs (e.g. "HALEU TRISO, 15.5%"), from a sourced fact; links the developer to Fuel and materials; Funding: funds and invests_in links plus deal terms (#264): awards, rounds, and company-level Form D rounds that name no investors; Map edges: signed only, MOUs are Notes (#363); Deals and links still lists every published, sourced link, early-stage ones included, each with its stage label (MOU, LOI, term sheet) so it can't read as signed |
| Power plant owners and operators | Plants operated, Plants owned, Operating capacity | Plants; Units by status; Power deals; Suppliers and services | Plants operated and owned: from the operates links (NRC) and owns links (EIA-860 owners, #382); a share only where the source states it; Operating capacity: operating units only (PM, 16 Oct); Units by status: counts from the units table |
| Fuel and materials | What it makes, Facilities, Enrichment level (enrichers, fabricators), Capacity (later, when the data exists) | Facilities; Who it supplies; Supplied by; Funding | What it makes and Facilities: from its roles and facility types (enrichment, conversion, fabrication, HALEU, TRISO, isotopes). Fuel cycle plants from NRC's fuel cycle facilities list (#386); mining from NRC uranium recovery (#275); isotopes from isotopes.gov (#276); Capacity: later, when a stated-capacity field (value, unit, quote) exists; left out until then. Then in the source's own unit for its stage (mining lb U3O8 a year, conversion tonnes U as UF6 a year, enrichment SWU a year, fabrication tonnes U a year, isotopes Ci a week), never converted, and labelled licensed or actual; Enrichment level: LEU, LEU+ (to 10%), HALEU (to 19.75%), from a sourced fact; Supplied by: from supplies links pointing at it; Customers: from supplies links |
| Components and manufacturing | What it makes, Customers, Facilities | Who it supplies; Facilities | What it makes: from its roles and its supplies links' details; Customers: from supplies links |
| Services and engineering | Services, Clients | Clients and contracts | Services: from its roles (reactor services, regulatory consultant) and contract details; Clients: from supplies links, dated. Plants served: later, when the data exists (no plant link type for services yet; needs a DATA.md decision) |
| Waste and decommissioning | Services, Sites, Plants being decommissioned | Sites and projects; Clients | Sites: from its links to facilities (decommissioning status from the site); Licence transfers: later, when the data exists. Shown only from a source that states the transfer of the NRC licence (and trust fund) and its date; an owns link, dated or not, is ownership, not a transfer (DATA.md separates licensed operator from owner); Clients: from supplies links |
| Power buyers | Nuclear power deals, Sellers, Contracted MW (once stored) | Power deals; Investments (when it also invests) | Deals: signed only; early-stage ones are Notes with their stage (#363); Contracted MW: left out until #264 stores MW with its basis (capacity, MWh a year, "up to"); then the sum of signed PPAs and virtual PPAs stated as capacity in MW only, labelled "From N signed deals, incl. virtual" when any are virtual. Deals stated as energy (MWh a year) are never added to it: they show their own MWh a year in the table. Frameworks and investments stay out of the sum. Per-deal figures and kind in the table once stored |
| Investors | Companies funded, Focus, Total disclosed | Investments; Invests alongside | Investments: from invests_in and funds links (hand research for equity; Form D names no investors); Total disclosed: only amounts the source attributes to this investor (a round's total isn't its share); otherwise show the count of companies and leave the total out; Invests alongside: only from a sourced shared round (#264), never from two investors funding the same company at different times; Focus: from the funded companies' technology tags |
| Government and research | Kind, Awards given | Awards and funding given; Programs (later, when the data exists); Labs and research sites; Research partners | Awards given: deal terms (award) on funds links; USAspending, DOE today; Programs: later, when the data exists (the deal term holds only the assistance listing code; it needs its official title); Labs and sites: from its facilities (isotopes.gov #276; research and test reactors from NRC's list, #387) |

### Plant profile (`/plants/plant-vogtle`)

What a plant or site is, whether it runs, and who owns and operates it. **For:** Someone looking up a plant: a reporter, a local resident, an analyst, a buyer of power.

- **Questions, in order:** 1. What is it, and is it running? 2. Where is it? 3. Who owns it, who operates it, and are they the same company? 4. How big is it? (units, operating capacity) 5. Which reactor type and developer? 6. Who buys its power? 7. Where's the proof?
- **Sections, top to bottom:** Header; Breadcrumb: Nuclear Directory › Plants and sites; Name, the ownership sentence; one line with the tags (Power plant, reactor type) then the status ("● Operating · 1 unit"), the status dropping under the tags only when it can't fit (Tidy head, #923: the company page's rhythm, no "See all"); Key facts: Type, Status, Location, Owners, Operator, Reactor developer, Reactor type, Capacity; Connections map (#363); Companies (n); Units (table; cards on phones): type, capacity, status, commercial operation, licence expiry, docket; Sources (n), ending with a "Cite this page" line; Report a correction; Footer.
- **Above the fold:** at 390, header, crumbs, name, the ownership sentence, the type chip, the first key facts (Type, Status). At 1440, name, ownership sentence and chips on the left; all key facts on the right.
- **Key facts and sources:** The ownership sentence (Founder): "Owned by Georgia Power, Oglethorpe Power, MEAG Power and Dalton Utilities. Operated by Southern Nuclear, a different company." or "Owned and operated by Constellation." From the owns and operates links; only signed, sourced ones. Only the operator sourced: "Operated by Constellation." on its own; never "owner unknown" or an inferred owner; Status and type: the site's own, once sourced; Capacity: operating units only (PM, 16 Oct), labelled MWe with the note "Net summer capacity, from EIA" (DATA.md D2); Reactor type: from the units when they agree; Reactor developer: only from a sourced link between the developer and the plant or its units, never inferred from the reactor type (AP1000 is not proof of Westinghouse). Source: NRC unit pages (#388); Owners' shares: a percentage only where that owns link's source states it; otherwise names without shares. EIA-860 Schedule 4 (#382) brings sourced shares; On phones the sentence names up to 2 owners, then "and N others", which jumps to the Owners row with every owner; desktop names them all. It's body text, so it may wrap to 2 lines.
- **Links in:** Plants and sites list; Company profiles; Search (units land on their row). **Links out:** Owner and operator profiles; Units' NRC dockets; Sources.
- **25 Oct (#557):**
  - **Layout:** the company page's layout.
  - **Header:** the owner and operator sentence under the name (phones: two owners, then "and N others"), then the tags and the status on one line ("● Operating · 4 units"; Tidy head, #923).
  - **Owners and operator:**
    - **Owners:** one row per owner, with a share bar (112px desktop, 72px phones) only where a source states the share.
    - **Operator:** one row per company, its unit links folded in.
  - **Units:** the units table keeps `#unit-<slug>`. Status everywhere is a mark and a word.
- **Keep:** key facts, the ownership sentence, Owners and operator (which replaces Companies, with the same links), Units, Sources (in the quiet line). **Removed (approved 25 Oct):** "Not verified yet" and the same items as the company page.
- **Spec:** #209, #246, #268, #363, #557, Founder note 18 Oct

### Unit (`/plants/plant-vogtle#unit-vogtle-unit-3`)

One reactor's facts. A row on its plant's page, not a page of its own. **For:** Someone who searched a unit name ("Vogtle 3") or follows an NRC docket.

- **Questions, in order:** 1. What kind of reactor, and how big? 2. Is it operating? 3. What's its NRC docket?
- **Sections, top to bottom:** Its plant page, scrolled to the Units table; The unit's row highlighted with a :target style (card on phones), the plant name pinned above: Reactor type, Capacity, Status, Commercial operation, Licence expiry, NRC docket, Sources.
- **Above the fold:** at 390, the highlighted unit card, with the plant's name pinned above. At 1440, the Units table with the row highlighted.
- **Key facts and sources:** Every unit row carries the id unit-<slug>, so the anchor always lands; Reactor type, capacity, status: per unit, sourced; Commercial operation and Licence expiry: from the NRC ("is it running, and until when"); NRC docket: links to the NRC.
- **Links in:** Search results for a unit name; Connections that point to a unit. **Links out:** The NRC docket page; The plant's owners and operator.
- **Keep (nothing live is removed):** Units stay rows on their plant page (confirmed); nothing is removed; Don't add a standalone unit page: it would split the plant's sources.
- **Spec:** #136, #333

### Search (`Search box (every page) → /companies?q=…`)

Find a company, plant or site by name, alias or topic. **For:** Everyone; it's the main action.

- **Questions, in order:** 1. Is it here? 2. Is it a company or a plant? 3. If not, what's close?
- **Sections, top to bottom:** Instant results under the box: Companies, Plants and sites (5 each), All results ›; Results page: title "Results for …" + count; Filters; Companies; Plants and sites; No results: the 3 closest names by trigram match (#223) + Report a missing company.
- **Above the fold:** at 390, the instant results; on the results page, the title, Filters and the first 4 results. At 1440, instant results in place; the results page through about 10 results.
- **Key facts and sources:** Matches name, aliases, legal name, plant and unit names; Plain group labels; no record types.
- **Links in:** The search box on every page. **Links out:** Profiles (units land on their plant row); Corrections (missing company).
- **Keep (nothing live is removed):** Everything search shows today stays; Add the no-results suggestions and Report a missing company.
- **Spec:** #223

### Tag page (technology) (`/companies?tag=smr`)

Everyone working on one technology tag: fission, fusion, smr, microreactor, and next htgr and fhr. HALEU is a fuel (Fuel and materials), not a tag. **For:** Someone who searched a technology or tapped a technology tag.

- **Questions, in order:** 1. Who's working on it? 2. What is it, in one line? 3. Which plants or sites use it?
- **Sections, top to bottom:** the category page's layout (#560): the index with no entry selected; Title: technology name + count (no square); One-line definition from the Tag `about`; Companies, in the same rows; Plants and sites using it (left out while unit technology is empty: 0 of 173 today); Footer.
- **Above the fold:** at 390, title, definition, the first 4 companies. At 1440, title, definition, about 8 companies.
- **Key facts and sources:** Definition: plain, one line (VOICE.md); Companies tagged with it; plants whose units use it, once unit technology is populated; URL scheme: ?tag=… as shipped in #281 (directory#index). ?technology=… stays a working, combinable filter (it includes coolant values such as molten_salt that aren't tags), so it isn't redirected; the only legacy redirect is ?category=fusion to ?tag=fusion; Indexing: a noindex meta below 5 results, and the sitemap lists only tags with 5 or more.
- **Links in:** Technology tags on profiles; Search engines, only when it has 5+ results. **Links out:** Profiles; The full list with the filter.
- **Keep (nothing live is removed):** New page (confirmed); nothing removed; Indexed by search engines only with 5+ results (noindex below that).
- **Spec:** new

### The data (`/data (coming)`)

Download the whole dataset and cite it. **For:** Researchers, journalists, analysts; anyone who wants to reuse or cite the data.

- **Questions, in order:** 1. What's in it? 2. How fresh is it? 3. How do I cite it? (DOI) 4. Can I reuse it? (licence) 5. How is it checked?
- **Sections, top to bottom:** Title + one-line summary (records, links, sources, last updated); Download: CSV and JSON, with size and date; Cite this: DOI + citation text + Copy; What's inside: tables and fields; How it's made, in plain words: automated crawls and checks, then a person approves every fact; corrections; Versions and changes; Licence.
- **Above the fold:** at 390, title, summary, Download, the top of Cite this. At 1440, title through Cite this.
- **Key facts and sources:** Counts, version and last updated: from the release's latest.json (#378); DOI: the Zenodo concept DOI, with the citation line from the release README (#378); Licence: CC BY 4.0, data only ("open data", never "open source"); No reviewer names on this public page: Joy and Aminah are admin only.
- **Links in:** Footer; Profiles' Sources ("Get the whole dataset"); Papers and articles that cite the DOI. **Links out:** Downloads; DOI page; Corrections.
- **Keep (nothing live is removed):** New page; nothing removed; Don't add a form or sign-up before download.
- **Spec:** #185, Founder memo

### Report a correction (`/corrections/new`)

Tell us something is wrong or missing. **For:** A visitor who spotted an error; often someone from the company itself.

- **Questions, in order:** 1. What am I correcting? 2. What should I write? 3. What happens next?
- **Sections, top to bottom:** Title; About: the record or fact it came from; What should change? (textarea); Email (optional) + why we ask; Send; Sent page: what happens next.
- **Above the fold:** at 390, everything to Send. At 1440, the whole form.
- **Key facts and sources:** The record and fact are filled in from the link that opened it.
- **Links in:** Report a correction on every profile and fact; No results in search. **Links out:** Back to the record.
- **Keep (nothing live is removed):** Everything stays: About, the textarea, optional email, the hidden honeypot; Don't add a required email or a captcha.
- **Spec:** #103

### Admin: Today (`/admin/checks`)

The admin's daily plan: four steps, then done. **For:** The admin, in short bursts, often on a phone.

- **Questions, in order:** 1. What do I need to do today? 2. How long will it take? 3. What will my click do? 4. Am I done?
- **Sections, top to bottom:** Greeting + 4 steps · minutes + who are Joy and Aminah; 1 Crawled and checked by Joy; 2 Aminah's review (paste); 3 Review and accept (opens the list; kind and source filters and Next page kept). Joy's safe updates (S1, #389, when switched on) sit here beside Aminah's list, taken by the same Accept; plus two smaller lists: Would be safe (class off: shown, not taken) and Not safe (folded, each with its reason); 4 Left for you; You're done for today.
- **Above the fold:** at 390, the greeting and all four steps. At 1440, the whole plan.
- **Key facts and sources:** Crawl run counts; Joy's and Aminah's verdicts per fact; Gates still run behind every click; Plain words in the interface; the recorded history reason keeps "safe class S1" for the audit.
- **Links in:** Admin nav: Today (count). **Links out:** Fact pages; Correction requests; Sources.
- **Keep (nothing live is removed):** Everything Checks does today stays, reorganised into the four steps: the Read, Same and Waiting counts (step 1); Data Quality's list and Accept (steps 2 and 3); the kind and source filters and Next page (step 3, above the list); every fact page link (step 4); Only wording changes: plain words replace claim, verifier and S1 in the interface.
- **Spec:** #373

## Categories

Home and the directory show the nine buckets of companies (docs/DATA.md section 4, #281) plus Plants and sites, in visitors' words (see `VOICE.md`). A bucket is presentation only: `Bucket` computes it from published, sourced roles and links, and nothing is stored. A company appears in every bucket its facts put it in; a bucket with no companies is hidden from the pills, the home boxes and the sitemap. Slugs never change once launched: a bucket that took over an older category keeps its slug.

| On screen | Slug | What it selects | Order |
|---|---|---|---|
| Reactor developers | `reactor-developers` | roles `reactor_vendor` or `project_developer` (designs reactors or develops new nuclear plants) | 1 |
| Fuel and materials | `fuel` | roles `fuel`, `coolant` and their children, `isotopes` | 2 |
| Components and manufacturing | `components` | role `components` | 3 |
| Waste and decommissioning | `waste-decommissioning` | role `waste_decommissioning` | 4 |
| Power plant owners and operators | `utilities` | roles `utility` or `operator`, or a current owns or operates link to an operating power reactor | 5 |
| Plants and sites | `plants` | facilities, not organizations: sites only, units sit under them (all facility types) | 6 |
| Power buyers | `power-buyers` | role `data_center_offtaker`, or the buyer in a power deal, unless it's a utility | 7 |
| Services and engineering | `services` | roles `reactor_services` or `regulatory_consultant` | 8 |
| Investors | `investors` | role `venture_capital`, or the funder in an *invests in* or *funds* link, unless it's government | 9 |
| Government and research | `government-research` | roles `government_agency`, `national_lab`, `university` or `research_organization` (EPRI) | 10 |

Where one label fits (the breadcrumb, a company's link card), a company shows its first bucket in this order. Its page lists them all under "Type".

Each bucket has a line icon (`icon("bucket-<slug>", set: :nd)`; Design's handoff on #322) in its own colour, always beside its name. Only the icon has colour (28 Dec): a selected pill or chip is `paper-sunken` with an ink border and ink text. Plants and sites stays ink. Kinds of site have their own line icons (`site-*`, chosen by `site_icon_name`) in the ring on plant rows, search results and the plant page.

Tags have their own list pages but aren't navigation (`Tag`): `/companies?tag=fusion` (technology `fusion`), `?tag=uranium` (role `mining`) and `?tag=isotopes`. The old Fusion category address redirects to the fusion tag page. Each box shows two or three real example names, picked from the most connected verified organizations in that bucket.

## Relationship map visual language

- **Nodes:** an organization is a solid circle (`inverse` when selected, `ink` otherwise). A facility is a hollow circle with a `control` stroke, so organization and facility differ in shape as well as fill.
- **Edges:** 1px `control` lines. *Supplies* and *vendor for* are solid. *Invests in* is dashed (4 4). *Offtakes from* is dotted (1 3). *Owns* and *operates* are solid with a small arrowhead. Every edge type carries a `data-sm` label on hover; never tell types apart by color alone.
- **Selection:** clicking a node fills it `inverse`, raises its edges to `ink` and opens its summary in the detail panel without leaving the map.
- **Labels:** org names in `small`, `ink`, on one line, following "Text in a box stays on one line": fit by measuring, down to the floor (12px on phones), then the record's `short_name`, and an ellipsis only as the last resort, with the full name in `<title>`, the aria-label and the detail sheet. Don't hide labels at small sizes; the map uses short names instead (#363).

## Components and alignment

**25 Oct: the next set is specced in #558.** It covers Row (`nd-line`), the chip family (`nd-chip`), Page head (`nd-pagehead`), Index (`nd-idx`), Glance panel (`nd-glance`), Status mark (`nd-st`), Section head, Toolbar (`nd-toolbar`) and Quiet line (`nd-quiet`). They replace `nd-listrow`, `nd-listhead`, `nd-pill`, `nd-overview`, `nd-src` boxes and `nd-badge` on public pages as each page moves over (#560, #556, #557). The design system canvas shows them with previews; until they ship, the inventory below describes the live classes.

Every page is built only from these components, in the order its page entry gives (Information architecture). The canvas has each one drawn with the site's own CSS: [Components and alignment](https://claude.ai/artifact/AyVhJjG4kLvYBmXdcHeAAb) (private; ask Tosin for access), 18 Oct. Approved by Tosin, 18 Oct. Nothing a page shows today is removed by these rules; they only align, space and restyle.

### Alignment rules

These hold in the key facts panel and in every component that pairs a label with a value.

- **Two edges, each shared.** When a value sits beside its label, every such value starts on the value column's edge. When it sits under its label (a row of chips, a list of names, and every row on phones under 480px), it starts on the label's edge. Text, a link, a list, a number and a chip all follow the same rule.
- **Chips are optically aligned.** A chip's first glyph (its icon, or its first letter when it has none) sits on the value edge. The pill's padding hangs into the gutter. No component pushes a value right with its own padding.
- **Label to value: 4px (`--nd-space-1`)** when the label sits above its value (phones, and any stacked row at every width). Never negative and never collapsed.
- **Row to row: 12px**, on phones and desktop: the 4px row gap plus 8px (`--nd-space-2`) above each label.
- **Side by side (desktop):** the label column, a 16px gap (`--nd-space-4`), then the value edge. A value that needs more room than the value column (a list of two or more names, a row of chips) goes under its label at the panel's full width, with the 4px gap.
- **Source markers** follow their value on the same line and never start a line (the one-line rule). They never move the value edge.
- **Checked in tests:** the no-wrap audit (`test/support/no_wrap_audit.js`) also checks that each value's first text or glyph sits on its own edge (value column or label) to within 1px, and that each label-to-value gap is the token. A hanging pill stays inside the panel at 390.

### Source markers in key facts

**A company's own sources show once; a row has its own markers only when that fact has its own source.**

- Under the key facts, one line links the record's own evidence. It names a fact only when a check, run as the page is drawn, finds a record quote that states the value shown (#407). The loader's checks and production snapshots aren't enough, because a later edit can change a value without a new quote.
  - **Company:** "About this company: sources 1 2 3". Once #407 lands, the line names Legal name and Headquarters when its check passes for them ("Headquarters and legal name: from these sources together 1 2 3"). Website and other names aren't named.
  - **Plant:** "About this plant: sources 1 2", from the site's own evidence. Once #407 lands, it names Docket and Location when its check passes for them; Type and Status once #398 lands.
- "Together" says the sources back the named facts as a set, not each source each fact. Record evidence doesn't record which field it backs yet (#398).
- The numbers are the Sources list's, in reading order, so the description's markers and the line share them. Nothing is dropped: the line is the same set of record sources each of those rows showed.
- Role, technology, link and unit evidence keep their markers on their own rows, and aren't repeated in the line.
- Every source still appears once under Sources, linked, with its checked date.
- When #398 lands and record evidence names the field it backs, each of those rows (Headquarters, Legal name, Website, Also known as; on plants Type, Status, Location, NRC docket) gets its own markers back. The line then holds only the sources that back no single field.

### Type chip in key facts

The Type row is stacked at every width. Its chips sit 4px under the label (no negative margin). The pill hangs left by its own 8px padding, so the category icon sits on the value edge.

### Inventory

Spacing in px with its token; a value with no token is listed under "Not yet to the rules", to fix when the component is next touched.

| Component | Class | Anatomy | Spacing | 390 | 1440 | Not yet to the rules |
|---|---|---|---|---|---|---|
| Key facts panel | `nd-overview` | label (`dt`), value (`dd`), `__line`, `__val`, `__cites`; `__keep` and `__last` for a list's last name; `__stack`; `__foot`; `__fix` | padding 24 (space-6); gap 12 row, 16 column; foot 16 above | one column, label above value | label column and value column; lists and chips stacked | the stacked row's −8px margin; the 2px phone label gap |
| Type chip | `nd-bucketchip` | category icon, `__full`, `__short` | padding 2 10 2 8; icon gap 6; chips gap 4 and 8 | stacked, full width | stacked, full width | the text starts 30px in from the value edge |
| Source marker | `nd-src` | number linked to `#source-n`; in fact rows, the domain and checked date; in an opened row (`nd-src--plain`, #655) only the domain, a muted link to the source page, after the quote and before "Open <company>", with no checked date and no confidence (the date stays in the page's Sources list) | padding 1 6; 4 before (space-1); 44px tap area on touch | same | same | record sources repeat on every record row |
| Breadcrumb | `nd-breadcrumb` | links separated by › (CSS), no current-page name | none | one line | one line | no spacing tokens |
| View in admin (admin only) | `nd-adminstrip` | one 13px link, right-aligned with the site header's content; on company and plant pages, only for a signed-in admin (#1024) | padding 8 above | a band line above the wordmark, 44px tall by touch | a band line above the wordmark | none |
| Crumbs (admin only) | `nd-crumbs` | links separated by " / " | none | one line | one line | no spacing tokens |
| Profile header | `nd-profile` | mark (56px), name, summary with its sources, role tag row (`nd-tag`) | gap 16 and 20; main gap 10 | mark above the name | mark beside the name | 20 and 10 aren't tokens |
| Fact row | `nd-factrow` | who → what, detail, quote (`nd-quote`), side (sources, confidence, Report a correction) | padding 14 0; gap 6 and 16 | one column, side wraps under | two columns | 14 and 6 aren't tokens |
| Units table | `nd-table--cards` | header, cells; a Sources column when any unit is sourced | th 8 16; td 12 16 | each unit a card (label 9rem, value) | table | the card's value edge differs from key facts |
| List row | `nd-listrow` | mark (40px), name, description, capacity (plants), side (place, connections) | padding 14 4; gap 4 and 16 | side moves under the text | three columns | 14 isn't a token |
| Category pills | `nd-pill` | pill and count | padding 7 12; gap 8 | one row, scrolls, fades | wraps | 7 isn't a token |
| Category box | `nd-cat` | name, examples, count (desktop head) | padding 14 16 (12 on phones) | stacked | grid | 14 isn't a token |
| Section head | `nd-sec-h` | title and count | 12 above | same | same | |
| Sources list | `nd-sources` | number, title, domain, checked date | row padding 10 0; gap 2 and 8 | a sheet on touch (`nd-sheet`) | list | 10 and 2 aren't tokens |
| Show more | `nd-more` | button under a long list | 8 above; 44px tall | same | same | |
| Empty state | `nd-notice` | one muted line, optional action | | same | same | |
| Missing facts | `nd-gaps` | what isn't sourced yet, each with Report a correction | | same | same | |
| Today steps (admin) | `nd-tiles--stages`, `nd-numtable` | four stage tiles; counts per source | td 12 14; th 10 14 | tiles become 72px rows | four tiles | 14 and 10 aren't tokens |
| Connections map | `nd-map`, `nd-notes` (#400) | the map, then the details card, Notes and "Show connections as a list" under it | | after key facts; two or three nodes to a row, alternate rows staggered | full width under the profile header | |

Every page also has the site header (`nd-sitebar`: wordmark and search box; not on Home), the footer (`nd-footer`) and the page frame (`nd-page`). Other negative margin to remove when touched: `nd-listhead` (−24px).

### Components by page

Square brackets mark a component shown only when its data exists, or one that's approved and coming.

- **Home (`/`):** wordmark; search box (large); category cards, the title with its count linking to the list (a zero count hides its card); footer. **A company appears in only one card** (Tosin, 18 Oct): cards fill in display order, and each skips names an earlier card already shows. A header count stays the category's real total. A card left with fewer than three names shows what's left; with none left, it keeps its title and count.
- **Company list, category and tag pages (`/companies`, `?category=`, `?tag=`):** header; category pills (current on a category page); list head; filters (a sheet on phones); list rows, or the empty state; [with a search, two groups]; footer.
- **Company profile** (like the plant profile, no counts beside section headings, group labels or in the index; Tosin, 28 Dec): header; breadcrumb; profile header; key facts (Type, record facts, roles, technology, headquarters, founded, parents, subsidiaries, source line); [connections map: after key facts on phones; on desktop it runs full width under the profile header, above key facts and the lists]; the category's own sections; Deals and links; Plants and sites; [missing facts]; Sources with the cite line; Report a correction; Similar companies (up to five, in the shared bare company row, no count); footer.
- **Plant profile:** header; breadcrumb; profile header; [owner and operator sentence]; key facts ("About this plant" line); [connections map: after key facts on phones; on desktop it runs full width under the profile header, above key facts and the lists]; Companies; units table; [missing facts]; Sources; footer.
- **Unit:** its row on the plant page, highlighted.
- **Search:** instant results (group label, rows with a 32px mark); no results, or All results. On the home page the empty, focused box shows Browse: the label, then a row per category (28px category square, the full name as on the cards, count on the right in `type-data`; 52px rows on phones; the two long names drop to 13px on phones and to their short names under 360px), Plants and sites last, ink on `paper-sunken` (#909).
- **Report a correction:** [alert]; what you're correcting; the form; Send; back link.
- **Today (admin):** admin shell; date head; stage tiles; [counts per source]; [step 3 lists, #373].

## Iconography

- The icon set is **Phosphor** (MIT licence), chosen because one family gives two matching weights. The files the site uses so far are in the `Icons` asset group.
- **Regular** for everything on paper: controls, chips, lists, search. **Bold** only inside solid `inverse` badges and fills.
- Sizes: 16px in buttons, chips and table cells; 12px inside badges and source chips; 20px in the search field and lists; 24px in empty states. Use the `nd-ic` classes.
- Icons take `currentColor`: `ink` by default, `ink-muted` beside metadata, `on-inverse` on the banner. Inline the SVG so the colour follows the text.
- Fixed meanings: `magnifying-glass` search · `sliders-horizontal` filters · `graph` relationship map · `buildings` organization · `factory` facility · `link` source · `arrow-square-out` opens a source · `check` verified · `clock` pending · `x` rejected · `map-pin` location · `coins` investment · `plug` power and offtake · `flag` report a correction · `download-simple` export · `warning-circle` something that didn't go through: an admin action, or a failed pipeline run (always next to words; never for an advisory notice such as the 80% budget line). Don't reuse one for another meaning.
- Icons support a word; they never replace one. Status and relationship types are always written out.
- Never use atom, radiation or lightning icons. The one exception is the site icon: a nucleus with two crossed orbits, light on dark, drawn by `backend/script/build_site_icon.py`. It appears in two places only: the favicon and home-screen icon (still), and beside the wordmark on the home page (`shared/_site_icon`, #909), where its orbits draw in once on load and it takes the band's two colours: a white square with black orbits, in light and dark. Nowhere else, and never as an icon for nuclear power.

## Logos

- There is no Nuclear Directory logo yet; on the home page only, the site icon sits beside the wordmark (see Iconography). The name is set in Libertinus Serif 400, "Nuclear Directory", and served as an SVG of the letter outlines (`shared/_wordmark`, built by `script/build_fonts.py`) so the font never delays the header. Its box is the capital height, 22px in the header; the "l" and "d" rise above it and the "y" hangs 35% below, so keep `overflow: visible`. Put the name beside it as text for screen readers.
- Fonts are self-hosted Latin subsets (`shared/_fonts`); only Public Sans is preloaded, on the lists.
- Organizations get a **monogram**: their initials in `mono` on a `paper-sunken` square with a `rule` border. Their own logos are inconsistent in quality, so monograms keep the directory even. A company's own logo follows the spec below.

### Company logos (#944)

A company's logo shows **on its own page only**, beside its name (Tosin, 25 Nov). Lists, search, the map and the homepage stay text. A company with no logo that passes every rule here shows no mark, and its page looks as it does today. A logo identifies the company and never suggests it endorses us. A company can ask for its logo to come off through Report a correction.

Every rule is exact, so the processing step can enforce it in code. A logo either passes all of them or isn't shown. It's never stretched, redrawn or loosened to fit.

**Where it sits**
- In the page head's name row, left of the name (where a list page puts its category square), 12px (`space-3`) from the name. Its left edge lines up with the breadcrumb, and it's centred on the name row.
- Same size at every width, light and dark.
- No box, border, background or shadow: the mark sits on the paper.
- It isn't a link. It's decorative to screen readers (`alt=""`), because the name is beside it.

**One ink**
- Every logo is drawn in `ink`, the text colour, in both themes. No other colour, tint, opacity or gradient.
- The stored file is a one-colour alpha mask (PNG), drawn with `mask-image` over `background: var(--nd-ink)`, so it flips with the theme.
- Converting to one ink keeps the shapes and drops the colour. Any pixel with alpha of 8% or more and lightness (L*) of 90 or less becomes ink. Everything else becomes transparent, so a white knockout inside a mark stays a hole. Small white details count toward reject rule 8 but still become holes; more than 5% means the file is a version for dark backgrounds, or a lockup whose name is white.

**Symbol or wordmark**
- Use the company's symbol when it publishes one on its own: in its brand guide, its press kit, or alone on its site. Otherwise use its wordmark.
- Never both together, and never a symbol cut out of a lockup.
- Use the version made for a light background.
- After trimming, the mark's shape decides which rules apply:
  - **Symbol:** from 1.6 times taller than wide to 1.6 times wider than tall.
  - **Wordmark:** from 1.6 to 6 times wider than tall.
  - Anything else is rejected.

**Size (optical, not by box)**
- **Symbol:** the target is √(width × height) = 30px. If that would make either side longer than 36px, the mark is scaled down evenly until its longer side is 36px. A square symbol is 30 × 30, and a 1.6:1 symbol is 36 × 22.5.
- **Wordmark:** the target is √(width × height) = 44px. If that would make it taller than 24px, it's scaled down evenly to 24px tall. At 2:1 it's 48 × 24 (capped), at 4:1 it's 88 × 22, and at 6:1 it's 108 × 18.
- Scaling always keeps the mark's proportions. A cap only ever makes a mark smaller than its target.
- The mask is trimmed to the ink with no padding. Its size is the mark's display size, and it's stored at 3× (a 30px symbol is 90px).

**Files**
- **Source:** the company's own website, brand page or press kit, with its URL recorded like any other source. Never a logo service, a search result, Wikipedia or a screenshot.
- **Where to look first:** the company's press kit or brand page, then its media or newsroom page, and its homepage header last. Header logos are mostly lockups, white versions for a dark header, or sprites holding both. Of six homepage logos tried on 27 Nov, none passed.
- **Types:** SVG (preferred), or PNG or WebP with transparency. JPEG, GIF, ICO, PDF and EPS are rejected.
- **Size:** at most 500 KB. A larger file is rejected with "The file is N KB, over the 500 KB limit. Find a smaller SVG or PNG." A PNG or WebP is also limited to 25 million pixels (width × height), so a small file can't decode to gigabytes.
- **SVG safety (a security rule):**
  - Parsed against an allow-list: `svg`, `g`, `defs`, `clipPath`, `path`, `rect`, `circle`, `ellipse`, `line`, `polyline` and `polygon`, with only their geometry, fill, stroke and transform attributes.
  - Also allowed, because they draw nothing:
    - `title`, `desc` and `metadata`, which are read for checking and dropped before rendering;
    - on `svg`, the attributes `xmlns` and `xmlns:*`, `version`, `viewBox`, `width`, `height` and `preserveAspectRatio`;
    - `id` on any allowed element, because Illustrator and Inkscape exports put one on almost every shape. An `id` only names a part; a `clip-path` may still point only to a `clipPath`.
  - `style` and `class` attributes are still rejected.
  - Clipping is allowed inside the file:
    - `clipPathUnits` on `clipPath`;
    - `clip-path` and `clip-rule` on shapes, where `clip-path` is a `url(#id)` that points to a `clipPath` in the same file.
  - A plain DOCTYPE, as Illustrator exports carry, is dropped. A DOCTYPE that declares entities is rejected.
  - Rejected for anything else: `script`, `style`, `image`, `text`, `use`, `foreignObject`, filters, masks, patterns, gradients and animation.
  - Rejected for any `on*` attribute, and for any `href` or `url()` that points outside the file.
  - Rendered by a renderer that never runs scripts or fetches.
- **Raster quality:** in a PNG or WebP, the trimmed mark is at least 3× its display size on both sides, so the output is never enlarged. An SVG is rendered at the output size.
- **Kept with each logo:**
  - only the processed mask, at most 50 KB;
  - the file's URL and the page it was found on;
  - the date it was fetched and the original's sha256;
  - each processing step that was applied.
- **The original is kept only while the logo is pending** (500 KB at most). It's deleted when the logo is approved or rejected, so an approved logo never costs more than 50 KB and keeps only the original's sha256.
- **Re-processing** fetches the file's URL again. If the source is gone, the current logo stays and the admin gives a plain reason.

**Reject rules.** Any one of these means no logo, with the reason recorded:
1. The file type, size or SVG content breaks a rule under Files.
2. A raster has an opaque pixel in any of its four corners (a background, not transparency).
3. A PNG or WebP's trimmed mark is smaller than 3× its display size. An SVG has no pixel size, so it's rendered straight at the 3× output size and this rule doesn't apply to it.
4. The trimmed mark is wider than 6:1, or more than 1.6 times taller than wide.
5. The ink covers less than 15% or more than 85% of the trimmed area: a hairline, or a solid badge or app icon.
6. A part of the mark is thinner than 1.5px at display size all the way through. In the 3× mask, a connected shape vanishes entirely when eroded with a disc 4.5px across. Sharp corners and serifs that thin out at their ends don't count. The mask is thresholded at alpha 50% before eroding. Passes: a 3px stroke with pointed ends, or a serif that tapers into a stem. Fails: a separate 1px underline, or a dot under 1.5px across.
7. The one-ink version is empty, for example a white logo made for dark backgrounds.
8. Part of the logo is too light for one ink: of the visible pixels (alpha of 8% or more) in the file as read, before trimming, more than 5% have L* over 90. The reason is "Part of the logo is white or very light. Use the version made for light backgrounds." This stops a lockup with a white name from quietly becoming its symbol alone (Kairos Power's homepage logo, 27 Nov).

**Approval.** A logo that passes goes to Tosin in the admin as a pending logo. He sees the original, from the pending copy, beside the processed mark, at display size, in light and dark, and approves or rejects it. Only an approved logo shows. A source with more than one colour is flagged at approval, so he can check that two colours that touched didn't merge into one shape.

## Accessibility

- WCAG 2.2 AA. `ink` and `ink-muted` hold at least 6:1 on every paper token in both themes; `control` holds 3:1 for control edges.
- Full keyboard navigation, including the graph (Tab moves between nodes, Enter selects).
- Every state and relationship type is told apart by words and shape, never by color alone.
