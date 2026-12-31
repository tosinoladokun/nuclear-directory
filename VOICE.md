# Nuclear Directory voice guide

Read this before writing any text that appears on the site: page copy, headings, labels, buttons, empty states, errors, organization descriptions. `DESIGN.md` covers how things look; this file covers what they say.

Two project skills apply it:

- `ux-writing` (`.claude/skills/ux-writing`) for interface text: buttons, labels, filters, empty states, errors, forms.
- `humanizer` (`.claude/skills/humanizer`) as a last pass on any prose, to remove the habits that make text read as machine-written.

Where those skills and this guide disagree, this guide wins. The overrides are listed at the end.

## Who we write for

Investors, startup business development teams, analysts, journalists, policy staff and students. They know the industry or are learning it on purpose. They come to look something up, check it and leave. They do not need to be persuaded; they need to trust what they read.

## How we sound

**Say who does what, in words you'd use out loud.** We want to sound like the people who maintain this, explaining it to someone in the industry. Tosin set the rule with this rewrite of the data page (31 Dec 2026):

| Don't | Do |
|---|---|
| The dataset holds every published fact: companies, facilities and the links between them, with the public source of each fact. It covers the US nuclear industry. A new release comes out each month. | We release a new dataset every month. It has the companies and facilities in the US nuclear industry and how they all connect, with a public source for each fact. |

The first version has no sales words and no dashes. It still sounds machine-written, because nobody is in it.

### When we talk about our own work

This covers About, the data page, the README, release notes and messages to a reader.

- Write "we" when we do something: we release, check, approve, correct, leave out. Say it at most once in a passage, and only when it matters who did it. Then talk about the thing ("We release… It has…"). Tosin, 31 Dec: "reduce the we".
- Keep "we" true. Never mention a team, staff, reviewers or a review step that doesn't exist. About says who runs the site.
- Where we explain how facts are collected, say that AI models help find them and a person approves each one.
- The crawler is "it". Social posts have their own rule: official, with no "we".

### Join sentences that belong together

- Start with whoever does the thing, not with "the dataset", "the directory" or "a fact".
- Three short definitions in a row read like the label on a box. Join them.
- Use a list for things people look up and sentences for things people read.
- Say what is, not what isn't. Put the word that matters at the end of the sentence.
- Use the everyday word: "has", not "holds" or "comprises"; "says", not "states"; "how they connect", not "the links between them". This is for our own prose. Terms with an exact meaning stay ("holds the NRC operating license", "holds an ownership share"), and so do column names.
- Read it aloud. If you wouldn't say it to someone in the industry, rewrite it.

## Facts and company descriptions

Write these like a reference work: Wikipedia, a good trade publication's data desk, an NRC fact sheet written by someone who cares about readers. State the fact and show where it came from. Don't sell.

- Say what a thing is. "Kairos Power develops fluoride salt-cooled reactors." Not "Kairos Power is pioneering the future of clean energy."
- Use the industry's own words exactly: HALEU, SMR, offtake agreement, construction permit, docket number. Don't explain them inline; the glossary does that.
- Prefer numbers with units and dates to adjectives. "1,117 MWe, in service since 2024" beats "a major new unit".
- Third person for organizations and facilities, always. Never paste a company's own "we" or "our" into its description: on our page it reads as if we do the work. "You" is for the reader.
- Sentence case everywhere. Uppercase only where the design system sets it (Anton display type, `label` style).
- No exclamation marks, no emoji.

## Words visitors use

The database says "organization", "facility" and "role". Visitors don't. On screen, use their words:

| In the data | On screen |
|---|---|
| organization | company (or the specific kind: fuel supplier, power buyer) |
| facility | power plant, or plant and site when it includes test reactors and fuel plants. The one line that says what the site is, on Home and About, says "facilities" (Tosin, 28 Dec) |
| reactor_vendor | reactor designer (the role label and chip; prose may say "reactor developer" where a claim's wording needs it, e.g. "is the reactor developer for") |
| project_developer | project developer (builds and develops plants; with reactor_vendor it makes the Reactor developers category, a company with both shows both) |
| reactor_services | repair and services |
| components | component maker |
| isotopes | isotope producer |
| waste_decommissioning | waste and decommissioning |
| research_organization | research organization |
| utilities (bucket) | power plant owners and operators; "plant operators" where only a short label fits (homepage) |
| data center offtaker | power buyer |
| offtake agreement | power deal in navigation and suggestions; offtake agreement in the fact itself |

Name categories by what's in them, and show two or three real examples so people recognize them.

## Headings name what is on the page

A heading tells the reader what the section holds. It is never a slogan.

| Don't | Do |
|---|---|
| Trust is the product | How we check facts |
| The US nuclear industry, mapped | Nuclear Directory |
| Browse by role | Organizations by role |
| Recently verified | Recently added and changed |

## Page intros are one or two plain sentences

Say what the page is and what it covers. No tagline above the title, no promise below it.

> A reference to the companies and facilities of the US nuclear industry.

That line is settled for Home and About (Tosin, 28 Dec). Don't reword it.

## Prose has structure

Pages of running text (privacy, the crawler page, the disclaimer) are read in pieces, so they have a visible skeleton. Tosin's words: "the main thing, the text, the subtext, the reasons."

1. **An optional one-line summary** under the page title. Just say it, with no "In short:".
2. **Topic headings that name the section:** "Analytics", "Cookies", "Corrections". Headings name the topic; they don't make claims.
3. **A short lead sentence** that says what the section is about.
4. **Details as a list.** One fact per item. Number the top-level list of what a page covers ("1. Analytics, 2. Corrections, 3. Error reports") and any steps; use bullets for details.
5. **Link the companies named.** When a page names a service it relies on (PostHog, Sentry, Render, DB-IP), link the name to that company's privacy page or site: a plain inline link, no tracking parameters.

| Don't | Do |
|---|---|
| A heading that makes a claim: "We keep your country, not your IP address". | A heading that names the topic: "Analytics", then a short lead, then the details as bullets. |
| One long paragraph that mixes what's recorded, how it's stored and where the script loads from. | A lead sentence, then each of those as its own bullet. |

## Facts and sources

- Every factual sentence on a profile carries a source chip. If we can't source it, we don't publish it.
- State the relationship exactly, using the fixed verbs: *supplies*, *invests in*, *offtakes from*, *owns*, *operates*, *vendor for*. Never "is associated with" or "partners with" when the source says something more specific.
- Give dates as `2026-10-09` in data and tables, "October 2024" or "Oct 9, 2026" in sentences.
- Say what we don't know plainly: "Founding date not published." Don't guess and don't apologize.
- Counts and "as of" dates are data. Show them in mono, in a colophon line, not as big-number tiles.

## Interface text

- Buttons: verb plus object, sentence case. "Suggest an organization", "Report a correction", "Export CSV", "Clear filters".
- Filters and labels: plain nouns. "Role", "Technology", "State".
- Empty states say what happened and what to do next, flatly:
  > No organizations match these filters. Clear filters
  > Nothing matches "molten salt pump". Suggest an organization
- Errors say what failed and how to fix it: "Enter a link to a public source, starting with https://".
- Confirmations are short and past tense: "Correction sent. We'll review it against the source."

## Words and habits to avoid

- Slogans and aphorisms: "Trust is the product", "X, mapped", "Power starts here".
- Promotional words: pioneering, leading, cutting-edge, revolutionary, robust, seamless, unlock, empower, landscape, ecosystem (unless it means a biological one).
- Significance padding: "plays a key role", "marks a pivotal moment", "reflects a broader shift".
- Contrasts against something nobody said: "not just a directory, but…".
- Lists of three that exist for rhythm.
- Em and en dashes in prose. Use a comma, colon, period or parentheses.
- Sections that describe themselves: "Below you'll find…", "This page shows…".

## Overrides for the skills

The `ux-writing` skill was written for consumer apps. For this site:

- Ignore "focus on user benefits, not features". Describe what the data is.
- Ignore "hopeful, encouraging" empty states and "celebrate early wins". Keep empty states neutral.
- Reading level: write for professionals (its 9th–10th grade band), and keep industry terms.

The `humanizer` skill applies as written. Our text is reference text, so keep it "neutral and plain", and never add a fact, number or date that isn't in a source.

## Sources for this guide

- GOV.UK style guide and content design guidance: plain language, front-loading, no marketing tone.
- Wikipedia Manual of Style, "Words to watch", and "Signs of AI writing".
- Microsoft Writing Style Guide, for UI text conventions.
