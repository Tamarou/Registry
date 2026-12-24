# Page Parser and Checker Implementation Plan

> **For agentic workers:** this plan is executed through crochet (refinement, then execute). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Read a page's Markdown source into a tree, and list every mistake in it with its line number, against what that page is allowed to hold.

**Architecture:** `Registry::PageFormat->parse` hands the source to the CommonMark library, then walks its tree into plain Perl data, turning named blocks into forms and components and `{{name}}` into value nodes. Nothing outside a short list of node types gets through. `Registry::PageFormat::Check->check` compares the result with a contract, which here is plain data. Neither touches a database, the web or HTML output.

**Tech Stack:** Perl 5.42, Object::Pad, CommonMark 0.310100 over libcmark 0.30 or later, Mojo::JSON.

**Spec:** `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, sections "What a page looks like", "Platform web components", "Contracts" and "Testing". This is step 2 of its "Order".

## Global Constraints

- "with no database or web code in them, so they could become a CPAN module later": nothing under `lib/Registry/PageFormat*` uses another `Registry::` module, a database handle, or Mojolicious beyond `Mojo::JSON`.
- "checks work on structure and not on text patterns": a decision about Markdown is made on a CommonMark node, never by a regex over the source.
- "**Raw HTML is refused,** including comments, `<script>`, `<style>` and `<iframe>`." "HTML inside a code span or code block is text and is fine."
- "A value is always inserted as text, never as Markdown or HTML."
- "**A field that does not parse is an error naming its line.**" Nothing is dropped silently.
- Mistakes in a page are returned, never thrown. `parse` and `check` die only when called wrongly.
- Every message is one plain sentence an admin can act on. It says "platform web component", never "widget". Users never see the words "parser", "token" or "node".
- New files: `use 5.42.0;`, `use Object::Pad;` where there is a class, and two `# ABOUTME:` lines. Tests are real, with no mocks and no skips.
- Limits (my calls): 102,400 characters of source, 20 levels of nesting, 100 fields in a form, 200 choices in a list, 100 errors reported.

## Review Focus

1. **Text pasted from Word or the web**, with curly quotes, non-breaking spaces, tabs, Windows line endings and a byte-order mark. Expected: it parses, and curly quotes around a label give an error that says to use straight quotes. (Tasks 2 and 3)
2. **A block that is never closed.** CommonMark lets it swallow the rest of the page. Expected: an error on the line where the block opened, not a puzzling one per line after it. (Task 2)
3. **An address that looks relative and is not:** `//evil.example`, `/\evil.example`, `java&#115;cript:`. Expected: refused. (Task 2)
4. **A JSON block with the wrong shapes:** `"fields": "x"`, a number for a label, `null`, one object inside another 1,000 deep. Expected: one clear error, no crash. (Task 4)
5. **A page of nothing but mistakes.** Expected: the first 100 errors in line order and one more saying there are others. (Task 6)

## Files

| File | Holds |
|---|---|
| `lib/Registry/PageFormat.pm` | `parse`: limits, the CommonMark walk, links, images, values, named blocks |
| `lib/Registry/PageFormat/Document.pm` | the result: tree, errors, and what the page uses |
| `lib/Registry/PageFormat/Line.pm` | one field line into words, strings, lists and `key=value` pairs |
| `lib/Registry/PageFormat/Form.pm` | a form block, in short form or JSON, into one shape |
| `lib/Registry/PageFormat/Component.pm` | a platform web component block |
| `lib/Registry/PageFormat/Check.pm` | a document against a contract |
| `t/page-format/*.t` | one test file per module, plus `examples.t` and `hostile.t` |
| `docs/architecture/pages.md` | the format, for authors and for the next steps |

## The data

Every node is a plain hash with `type` and `line`. A type not listed here cannot appear.

| Types | Also hold |
|---|---|
| `document` `paragraph` `block_quote` `item` `emph` `strong` | `children` |
| `heading` | `level`, `children` |
| `list` | `ordered` (0 or 1), `start`, `tight`, `children` |
| `text` `code` `code_block` | `text` |
| `value` | `name` |
| `link` | `url`, `title`, `children` |
| `image` | `photo`, `title`, `children` (the description) |
| `softbreak` `linebreak` `thematic_break` | nothing |
| `form` | `id`, `submit`, `fields` |
| `component` | `name`, `heading` (undef or `text` and `value` nodes), `options` |

A field is `{ line, kind, id, label, help, required, placeholder, default, min, max, step, maxlength, choices, list }`, holding only what its kind takes; `default` is a list for `select-multi`. A choice is `{ value, label }`. `list` is the name after `@`, given instead of `choices`. An option is `{ line, name, text, parts }`, where `parts` are `text` and `value` nodes.

An error is `{ line, code, message }`, plus `tag` for refused HTML, and `to`, a last line, when only a range is known. Inside a paragraph or heading, CommonMark's own line numbers are not used, because it loses count: a line is the paragraph's first plus the breaks passed so far. When the paragraph covers more lines than its breaks explain (a heading underlined with `===` or `---` covers one more for its underline, and another when any line follows it), every error in it names its first and last line. Codes: `too_long too_deep html link image value unclosed form field component unsupported unknown_value unknown_list unknown_photo unknown_form missing_form unknown_field missing_field unknown_component missing_component option too_many`.

---

### Task 1: The CommonMark library, everywhere Registry is built

**Files:**
- Modify: `cpanfile`, `cpanfile.snapshot`, `Dockerfile`, `.github/workflows/ci.yml` (all six `apt-get install` lists), `CONTRIBUTING.md`
- Test: `t/page-format/library.t`

**Interfaces:**
- Produces: `CommonMark` 0.310100 in `local/`, and libcmark wherever Registry is built or run.

The cloud environment's setup script already installs `libcmark-dev` (perigrin approved it, 2026-12-24).

- [ ] **Step 1: Write the failing test** `t/page-format/library.t`:

```perl
my $doc  = CommonMark->parse_document("one\n\n> - two\n>\n>   ``` form x\n>   a \x{e9}\n>   ```\n");
my @seen;
my $i = $doc->iterator;
while ( my ( $event, $node ) = $i->next ) {
    push @seen, [ $node->get_start_line, $node->get_literal ] if $event == EVENT_ENTER && $node->get_type == NODE_CODE_BLOCK;
}
is_deeply \@seen, [ [ 5, "a \x{e9}\n" ] ], 'a block inside a list inside a quote: its line, and its text as characters';
```

- [ ] **Step 2:** Run `carton exec prove -l t/page-format/library.t`. Expected: FAIL, `Can't locate CommonMark.pm`.
- [ ] **Step 3:** Add `requires 'CommonMark', '0.310100';` and run `carton install`. The snapshot may gain `CommonMark` and `Devel::CheckLib` and change nothing else.
- [ ] **Step 4:** Add `libcmark-dev` to both stages of the `Dockerfile` (the second already installs `libpq-dev`), to every apt list in `ci.yml`, and to `CONTRIBUTING.md`, with `cmark` for Homebrew.
- [ ] **Step 5:** Run the test. Expected: PASS. Commit.

### Task 2: Ordinary Markdown, and what is refused

**Files:**
- Create: `lib/Registry/PageFormat.pm`, `lib/Registry/PageFormat/Document.pm`
- Test: `t/page-format/markdown.t`, `t/page-format/alone.t`

**Interfaces:**
- Produces: `Registry::PageFormat->parse( $source ) -> Registry::PageFormat::Document`. `$source` is a string of characters.
- `Document`: `tree()`, the `document` node; `errors()`, an arrayref in line order; `nodes($type)`, a list of that type in page order.
- Until tasks 4 and 5, a fenced block with a name gives a `code_block` node.

- [ ] **Step 1: Write the failing tests** in `markdown.t`:
  - `# Hi *you*` gives a `heading` of level 1 holding `text` and `emph`. A page using every ordinary construct gives only types in the table.
  - Values: `Hello {{ tenant.name }}!` gives `text`, `value` named `tenant.name`, `text`. It also works in link text, headings and image descriptions. `` `{{tenant.name}}` `` stays code.
  - `{{}}`, `{{Tenant}}`, `{{a..b}}`, `{{<%= 1 %>}}` and an unmatched `{{` each give one `value` error on their line. A name matches `/\A[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*\z/`.
  - HTML: `<b>x</b>`, `<!-- x -->`, `<script>`, `<?php`, `<!DOCTYPE html>` and `<![CDATA[x]]>` each give an `html` error with its line, and a `tag` for elements. No node holds the HTML.
  - Links: `/classes`, `classes`, `#top`, `?page=2`, `https://a.example`, `http://a.example`, `mailto:a@b.example` and `tel:+15550100` are accepted. `javascript:x`, `JaVaScRiPt:x`, `java&#115;cript:x`, `data:text/html,x`, `vbscript:x`, `file:///x`, `//evil.example`, `/\evil.example`, an empty address, and an address holding `{{` each give one `link` error. Each is written as `[x](<address>)` and as `[x][r]` with `[r]: <address>`. The full addresses are tried as bare `<address>` as well.
  - `![Kids](my photo)`, `[x](/my page)` and `[Home]({{ tenant.url }})` are only text to CommonMark. Text holding `](` gives a `link` error that says an address cannot hold a space.
  - Images: `![Children at the wheel](pottery-wheel)` gives `photo => 'pottery-wheel'`. No description, and an address not matching `/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/`, each give an `image` error.
  - Lines: with a mistake on lines 3, 9 and 14 of one page, inside a quote and a list as well, the errors name 3, 9 and 14.
  - `[a]: /x`, `[b]: /y`, `text <b>` on three lines gives an error with `line` 1 and `to` 3. A code span broken over two lines before the `<b>`, and a link whose title is on its second line, each give 1 and 2. `a\` then `b <b>` gives 2 and no `to`. A heading underlined with `===` gives its own line and no `to`.
  - A block opened on line 4 and never closed gives one `unclosed` error on line 4 and no other error from inside it. One closed on the page's last line, with no newline after it, gives none.
  - The same page with `\n`, with `\r\n`, and with a leading `\x{feff}` gives the same tree. `\x{a0}` and a tab survive in text.
  - 102,401 characters gives one `too_long` error and an empty tree. 21 nested quotes give one `too_deep` error.
- [ ] **Step 2: Write** `alone.t`: every file under `lib/Registry/PageFormat*` loads by itself, and afterwards `%INC` holds no `Registry/` file outside that tree, no `DBI.pm` and no `Mojolicious.pm`.
- [ ] **Step 3:** Run both. Expected: FAIL, `Can't locate Registry/PageFormat.pm`.
- [ ] **Step 4: Implement** `parse` and `Document`. Walk with CommonMark's iterator, not by recursion, so depth is counted before it can hurt. Join neighbouring `text` nodes before looking for `{{`. Look at the scheme on `$node->get_url`, which CommonMark has already decoded, and refuse any address holding a backslash, a control character or a space.
- [ ] **Step 5:** Run both. Expected: PASS. Commit.

### Task 3: Reading one field line

**Files:**
- Create: `lib/Registry/PageFormat/Line.pm`
- Test: `t/page-format/line.t`

**Interfaces:**
- Produces: `Registry::PageFormat::Line->read( $text ) -> ( \@parts, undef )` or `( undef, $message )`.
- A part is `{ is => 'word' | 'string', text }`, `{ is => 'list', items => [ { value, label } ] }`, `{ is => 'ref', name }` or `{ is => 'pair', key, part }`, whose own `part` is one of the others.

- [ ] **Step 1: Write the failing test**, a table of line and result:
  - `text-input name "Full name" "" x` gives a word, a word, a string, an **empty string**, a word. The reference parser loses the empty one, which would move `x` into its place.
  - `"say \"hi\" \\ bye"` gives `say "hi" \ bye`.
  - `[Docker "Redis Cache"]` and `["Docker", "Redis Cache"]` give the same items, with value and label equal. `[mon="Monday" tue=Tuesday]` gives values `mon` and `tue` with those labels, and `full_until_cutoff`, `tenant-wide` and `7` work as values too. `[]` gives no items.
  - `@time_zones` gives a ref. `label="Time zone"`, `min=1`, `default=[a b]` and `help="a = b"` give pairs. `"a=b"` is a string.
  - These give a message: `"unclosed`, `[a "b`, `a]`, `[a [b]]`, `label=`, `@`, `"a"b`, and `“Name”` in curly quotes, whose message contains `straight quotes`.
  - Tabs, runs of spaces and `\x{a0}` between parts all separate them.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Implement** `read` with one `\G.../gc` scanner. A pair's key matches `/[a-z]+/`; a ref's name matches `/[a-z][a-z0-9_]*/`. In a list, a choice's value is any run without spaces, commas, quotes, brackets or `=`, and commas separate as spaces do.
- [ ] **Step 4:** Run it. Expected: PASS. Commit.

### Task 4: Form blocks

**Files:**
- Create: `lib/Registry/PageFormat/Form.pm`
- Modify: `lib/Registry/PageFormat.pm`
- Test: `t/page-format/form.t`, `t/page-format/markdown-ui.t`, `t/page-format/markdown-ui/spec-0.4.md`

**Interfaces:**
- Consumes: `Line->read` (Task 3).
- Produces: `Registry::PageFormat::Form->read( %args ) -> ( $form | undef, \@errors )`, with `name` (`form` or `markdown-ui-widget`), `rest` (what follows it on the opening line), `text`, and `line`, the line of the block's first line of text. `parse` puts the `form` node in the tree.

What each kind takes, after its id. Everything positional may also be written `key=value`; giving it both ways is an error. No positional part may follow a pair.

| Kind | In order | Also |
|---|---|---|
| `text-input` `email-input` `tel-input` `textarea` | label, placeholder, default | `maxlength` |
| `number-input` | label, placeholder, default | `min` `max` `step` |
| `date-input` `time-input` `datetime-input` | label, default | `min` `max` |
| `select` `button-group` | choices or `@list`, default | |
| `select-multi` | choices or `@list`, default (one or a list) | |
| `slider` | min, max, step (1 when left out), default | |
| `checkbox` | label, default (`yes` or `no`) | |
| `file-input` | label | |

Every kind takes `label`, `help` and `required` (`yes` or `no`, kept as 1 or 0).

- [ ] **Step 1: Write the failing tests** in `form.t`:
  - The design's location form gives four fields with exactly the expected data, `time_zone` holding `list => 'time_zones'`, and each field's own line number.
  - Each kind, with everything it takes, gives the field in the table. A key it does not take gives a `field` error naming the key and the kind.
  - Errors, one each, on the field's line: an unknown kind (the message suggests the nearest within two letters); no id; an id not matching `/\A[A-Za-z][A-Za-z0-9_-]{0,63}\z/`; an id used twice; no label (the message shows `label="..."`); `required=maybe`; `min=x`; min above max; a default outside them; a default that is not a choice; a choice given twice; no choices; `date-input` with `2026-02-30`; `time-input` with `25:00`; `{{` anywhere in a field.
  - One bad line in the middle does not lose the fields around it, or their errors.
  - The form's own line: `form location "Continue"` gives id and submit. No id, an id already used on the page, and anything after the button text each give a `form` error. Submit is `Continue` when left out.
  - A form with no fields is accepted. One with 101 gives a `form` error, and a list with 201 choices a `field` error.
- [ ] **Step 2: Write** `markdown-ui.t`. Copy the examples of sections 3.4 and 5.1 to 5.13 into `spec-0.4.md`, each under its section number, with the specification's address and version at the top. Copy none of its prose: no licence for it was found, and this repository is public.
  - Each form widget's example, copied into a form by the test, gives exactly the data written beside it. The only errors are for a missing label, on the short forms of `select`, `select-multi`, `button-group` and `slider`, and on the JSON fields that have none.
  - Copied as it stands, an example that is not in a form gives one `form` error, whose message says to put it in one.
  - Six pairs of our own, one for each widget and each with a label, give the same data in short form and in JSON.
  - Every chart, quiz and question example, all of 5.7 to 5.13, gives one `unsupported` error, "Registry does not support charts, quizzes or questions."
  - Broken JSON gives one `form` error with the right line. The shapes in Review Focus 4 each give one error. An unknown JSON key is an error. JSON takes our keys, `required` as true or false, choices as strings or `{ "value", "label" }`, and `"choices": "@time_zones"`.
- [ ] **Step 3:** Run both. Expected: FAIL.
- [ ] **Step 4: Implement.** Turn JSON and the short form into one list of `{ line, kind, given }` first, then check that list in one place, so a rule cannot hold for one and not the other. A JSON field's line is its block's first line. A calendar day is checked by arithmetic, with no date module.
- [ ] **Step 5:** Run both, and `t/page-format/markdown.t`. Expected: PASS. Commit.

### Task 5: Platform web component blocks

**Files:**
- Create: `lib/Registry/PageFormat/Component.pm`
- Modify: `lib/Registry/PageFormat.pm`
- Test: `t/page-format/component.t`

**Interfaces:**
- Produces: `Registry::PageFormat::Component->read( %args ) -> ( $component | undef, \@errors )`, with the same arguments as `Form->read`. `parse` puts the `component` node in the tree.

- [ ] **Step 1: Write the failing test:**
  - The design's `program-list` example gives its heading and `location => 'main-studio'`, each on its own line.
  - A block with only a name gives a component with no heading and no options.
  - `location   main  studio ` gives `main  studio`: only the ends are trimmed. A value may hold quotes, `#` and `=`.
  - `# Classes at {{tenant.name}}` and `text Hi {{tenant.name}}` give `text` and `value` parts. `# *Hi*` keeps its stars: a heading is plain text.
  - Blank lines are ignored. A block with no name stays a `code_block`.
  - `component` errors, on their lines: two headings; an option given twice; an option with no value; an option name not matching `/\A[a-z][a-z0-9-]*\z/`; a block name not matching `/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/`; anything after the name on the opening line.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Implement**, using the value reader Task 2 made for text.
- [ ] **Step 4:** Run every file in `t/page-format`. Expected: PASS. Commit.

### Task 6: Checking a page against its contract

**Files:**
- Create: `lib/Registry/PageFormat/Check.pm`
- Test: `t/page-format/check.t`

**Interfaces:**
- Consumes: `Document` (Task 2) and the node shapes above.
- Produces: `Registry::PageFormat::Check->check( $document, \%contract ) -> \@errors`, holding the document's own errors too, in line order. A page may be saved when it is empty.
- The contract, every key of which may be left out:

```perl
{   values     => [ 'tenant.name' ],
    lists      => [ 'time_zones' ],
    photos     => [ 'pottery-wheel' ],
    forms      => { location => { required => 1, fields => { name => { required => 1 }, city => {} } } },
    components => { 'program-list' => { options => { location => { type => 'record', required => 1 } } },
                    'payment-form' => { required => 1 } } }
```

  `forms` is by form id, because a browser sends one form at a time: a step that needs two fields together must find them in one form. A form or component marked `required` must be on the page. A form's required fields matter only when the form is there.

  Option types: `text`, `number`, `yes_no`, `one_of` (with `choices`) and `record`. Only `text` may hold a value.

- [ ] **Step 1: Write the failing test:**
  - A page that keeps its contract gives `[]`.
  - Each `unknown_*` error names the thing, its line, and the nearest known one within two letters, or no suggestion when none is near.
  - A field the contract does not list is `unknown_field`, "This step does not read `citty`, so the answer would be lost. Did you mean `city`?" A required one that is not in its form is `missing_field` on the form's line, also when it sits in another form on the page. A form the contract does not list is `unknown_form`. A required one the page lacks, even one with no fields, is `missing_form` on line 1. An optional one left out is fine.
  - An option the component does not declare, a required one left out, and a value of the wrong type for each of the other four types are `option` errors. `text` accepts anything.
  - A required component that is absent is `missing_component` on line 1.
  - HTML whose tag is a known component adds how to write it: "Write it as a block that starts with ` ``` program-list`."
  - With no contract key at all, a page using a value, a photo, a form and a component gives one error for each: what is not listed is not allowed.
  - 150 mistakes give 100 errors in line order, then one `too_many`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Implement.** Nearness is edit distance, computed here; no new module.
- [ ] **Step 4:** Run it. Expected: PASS. Commit.

### Task 7: Hostile input, real examples, and the documentation

**Files:**
- Create: `t/page-format/hostile.t`, `t/page-format/examples.t`, `docs/architecture/pages.md`
- Modify: `CLAUDE.md` (one line under Key Patterns, naming the document)

- [ ] **Step 1: Write** `hostile.t`:
  - Every attack in the design's "Attack cases", placed in turn in a paragraph, a heading, link text, a link address, an image description, a form's button, a label, a choice, a JSON string, a component heading and an option. Each either gives an error or sits in the tree as text exactly as written, and no `link` in the tree has a refused address.
  - 102,400 characters of each of `[`, `![`, `*a_ `, `>`, `[a](b`, `<!--`, `` ` `` and `{{` parse in under two seconds each and do not die.
  - 3,000 pages, each a shipped example with random pieces cut, doubled or swapped, from a fixed seed: `parse` and `check` never die and never warn, and every error has a line within the page. A failure prints its seed.
- [ ] **Step 2: Write** `examples.t`: both pages in the design's "What a page looks like", and every example in `docs/architecture/pages.md`, taken from the document itself, under contracts written in the test. An example passes with no errors, unless the line above it is `<!-- error: CODE -->`, when it gives exactly that code.
- [ ] **Step 3: Write** `docs/architecture/pages.md`: the three additions to Markdown, the table of kinds of field, component blocks, every error code, with an example that causes it unless it takes more than a few lines (`too_long`, `too_deep` and `too_many` are tested elsewhere), the contract, and how this differs from Markdown UI. Say that nothing uses the format yet.
- [ ] **Step 4:** Run `carton exec prove -lr t/page-format`, then `carton exec prove -lr t/unit`. Expected: PASS with no warnings. Fix what fails in the module that owns it. Commit.

## Not here

- Turning a tree into HTML, contracts as code, versions and storage: step 3.
- The `class` option on blocks: step 6 adds it with the styles that need it. Until then it is an unknown key.
- Rules for pages of workflows tenants build, such as exactly one form and reserved field names: step 7.
- Whether a record named by an option exists: step 3 asks the DAO.
