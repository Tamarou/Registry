---
stability: 1
covers:
  - lib/Registry/PageFormat.pm
  - lib/Registry/PageFormat
  - lib/Registry/Theme.pm
  - lib/Registry/Theme
  - lib/Registry/Plugin/Pages.pm
  - lib/Registry/PageHtml.pm
  - lib/Registry/PageReader.pm
  - lib/Registry/FormNote.pm
  - lib/Registry/DAO/ThemePage.pm
  - lib/Registry/DAO/ThemeSettings.pm
  - lib/Registry/DAO/WorkflowSteps/PageEditor.pm
  - lib/Registry/Controller/PagePreview.pm
  - templates/page-editor
---
# Pages in Markdown

This is the format in which a tenant's admin writes a page. It cannot run
code, so a page cannot use a script to harm Registry or the people who read it.

**Not every page is shown from this format yet.** Those that are have a file under
`themes/1/pages`, such as the storefront, where families find a program. The list in the
page editor has them by name. `t/unit/page-list.t` lists those still to be converted.

**An admin changes a page in the page editor,** which is Pages in the menu. The admin of
every tenant on Solo has it, and so has the platform's admin. If that is you, start with
[Editing your pages](../guides/editing-pages.md). It takes you through each task. Come
here for all that a page can hold.

- To write a page, read [Writing a page](#writing-a-page).
- To work on the code, read [For developers](#for-developers) as well.

Most names in the examples, such as `main-hall`, `pottery-wheel` and the form
`camp`, are made up. So is the platform web component `example-list`, which only
shows how to write options. `program-list` is real.

## Writing a page

### A whole page

````markdown
# Spring classes at {{tenant.name}}

Wear clothes that can get **messy**! Every class includes:

- clay and glaze
- an apron to borrow
- a snack

New here? [Read about our teachers](/teachers).

``` program-list
# Open for registration
location main-hall
```
````

You write a page as plain text. A few marks say what each part is:

| You write | You get |
|---|---|
| `# Spring classes` | The main heading |
| `## What to bring` | A smaller heading |
| A blank line | A new paragraph |
| `**messy**` | **Bold** text |
| `*almost*` | *Italic* text |
| `- clay and glaze` | One line of a list |
| `1. Sign in` | One line of a numbered list |
| `> We loved it!` | A quotation |

These marks are called Markdown. Many other programs use them too.

Start each line at the left edge. A line that starts with four spaces after a
blank line is shown as you typed it, marks and all.

Lines with no blank line between them run together into one paragraph. To start a
new line without a new paragraph, as in a postal address, end the line before it
with a backslash: `\`.

Put a space after `#`, `-` and `1.`, or the mark is shown as you typed it. To
show a mark such as `*` itself, put a backslash before it: `\*`.

A numbered list counts up from its first number. You can type `1.` before every
line, or the numbers in order. For any other numbers, such as dates, put a
backslash after each number, `19\. June`, and a blank line between the lines.

A row of three dashes, `---`, draws a line across the page. Leave a blank line
above it, or the text above it becomes a heading.

Registry adds three things of its own: [values](#values), [forms](#forms) and
[platform web components](#platform-web-components).

### Values

```markdown
Welcome to {{tenant.name}}! We are glad you are here.
```

A value is a name in double curly brackets. Registry puts the real words in its
place, so families would read "Welcome to" and the name of your program.

Each page has its own list of values. You can use only those.

You can put a value in:

- ordinary text and headings
- the words of a link
- the description of a photo
- the heading of a platform web component, and an option that takes text

You cannot put one in a form or in the address of a link.

### Forms

````markdown
## Ask us anything

``` form contact "Send"
text-input name "Your name" required=yes
email-input email "Your email" required=yes
textarea message "Your question"
```
````

A form is a block. It starts with three backticks and ends with three backticks.
The backtick is this mark: `` ` ``. On most US keyboards it is the key to the
left of the 1.

The first line holds three things after the backticks:

1. The word `form`.
2. The form's id, here `contact`. It tells Registry which form this is.
3. The words on the button, here `"Send"`. If you leave them out, the button says
   "Continue".

Then each line is one field, which is one thing to fill in:

1. The kind of field, here `text-input`.
2. The field's id, here `name`. It tells Registry which answer this is.
3. The label, here `"Your name"`. This is what people see beside the field.
4. Anything else you want to say about the field.

Registry decides which ids a page can use, because it has to know what each
answer is for. The labels and the button are yours to change. So is the order of
the fields.

An id has no spaces. It starts with a letter, and holds only letters, digits,
hyphens and underscores, 64 at most. Two forms on a page cannot have the same id,
and neither can two fields in a form.

#### Put text in straight double quotes

````markdown
``` form contact "Send your question"
text-input name "Your name" "First and last name"
textarea message "What would you like to know?" help="Write \"call me\" if you want a call."
```
````

Labels, buttons and all other text go in straight double quotes: `"like this"`.
Word processors often turn them into curly ones: “like this”. A form does not
accept those, so type the quotes again after you paste.

To show a quotation mark inside the text of a field, write `\"`. The words on a
button cannot hold one.

#### Every kind of field

````markdown
``` form camp "Sign up"
text-input child "Child's name" "First and last name" required=yes
email-input email "Your email" help="We send your receipt here."
tel-input phone "Your phone"
textarea notes "Allergies" maxlength=500
date-input birthday "Birthday" max=2026-12-31
time-input pickup "Pickup time" 15:30 min=15:00 max=18:00
datetime-input visit "First visit" min=2026-06-01T09:00
number-input age "Age" min=5 max=12
select size [s="Small" m="Medium" l="Large"] m label="T-shirt size"
button-group swim [yes no "not sure"] label="Can your child swim?"
select-multi days [mon="Monday" tue="Tuesday"] [mon tue] label="Days"
select place @locations label="Where"
slider excitement 1 10 label="How excited is your child?"
checkbox photos_ok "You may take photos of my child"
file-input form_file "Signed health form"
```
````

After its id, a field takes some parts in a fixed order. The other parts are
written as a name, `=` and a value.

| Kind | Use it for | In this order after the id | Only with `=` |
|---|---|---|---|
| `text-input` | A few words | label, placeholder, default | `maxlength` |
| `email-input` | An email address | label, placeholder, default | `maxlength` |
| `tel-input` | A phone number | label, placeholder, default | `maxlength` |
| `textarea` | Several lines of text | label, placeholder, default | `maxlength` |
| `number-input` | A number | label, placeholder, default | `min`, `max`, `step` |
| `date-input` | A day | label, default | `min`, `max` |
| `time-input` | A time | label, default | `min`, `max` |
| `datetime-input` | A day and a time | label, default | `min`, `max` |
| `select` | One choice from a list | choices, default | `label` |
| `button-group` | One choice, with all of them in view | choices, default | `label` |
| `select-multi` | Several choices | choices, default | `label` |
| `slider` | A number between two others | min, max, step, default | `label` |
| `checkbox` | Yes or no | label, default | |
| `file-input` | A file to send | label | |

Every kind also takes `help` and `required`, with `=`. Every field needs a label.

The parts mean:

| Part | What it is | Example |
|---|---|---|
| `label` | The words beside the field | `label="Your name"` |
| `placeholder` | A hint inside an empty field | `placeholder="First and last name"` |
| `default` | The answer that is there at the start | `default=15:30` |
| `help` | A longer explanation | `help="We send your receipt here."` |
| `required` | Whether people must answer, `yes` or `no` | `required=yes` |
| `choices` | What people can choose from | `choices=[small large]` |
| `min`, `max` | The lowest and highest answer | `min=5 max=12` |
| `step` | The distance from one number to the next | `step=0.5` |
| `maxlength` | The most characters people can type | `maxlength=500` |

A default cannot be longer than the `maxlength`.

You can write any part with `=`. Do that to skip a part, such as a placeholder
you do not need. Once you use `=`, write the rest of that line with `=` too:

````markdown
``` form camp "Sign up"
text-input place "Pickup place" default="Front door"
time-input pickup label="Pickup time" default=15:30
select size choices=[small large] default=small label="T-shirt size"
```
````

#### Numbers, days and times

- Write a number in digits, such as `5` or `-1.5`, with no more than 15 of them.
  Every digit you type counts, zeros too.
- Write a day as year, month and day: `2026-05-01`.
- Write a time with 24 hours and two digits for the hour: `15:30`, not 3:30 pm,
  and `09:30`, not 9:30.
- Write a day and a time with a `T` between them: `2026-05-01T15:30`.

The default cannot be below the `min` or above the `max`. If you give a number a
`step`, choose a default that fits it. With `min=0 step=5`, 10 fits and 7 does
not. Registry does not warn you, but a browser may then refuse to send the form.

A slider always needs its `min` and `max`. Its step is 1 if you leave it out, so
give a smaller `step` if its `min` and `max` are less than 1 apart.

#### Choices

````markdown
``` form camp "Sign up"
select size [small medium large] medium label="T-shirt size"
select days [mon="Monday" tue="Tuesday"] label="Which day?"
button-group swim [yes no "not sure"] label="Can your child swim?"
select place @locations label="Where"
```
````

- Put the choices in square brackets, with a space between them.
- Put a choice of more than one word in quotes: `"not sure"`.
- To save something shorter than people see, write what is saved, `=`, then what
  people see: `mon="Monday"`.
- The default is what is saved: `mon`, not `"Monday"`.
- A name that starts with `@` is a list that Registry keeps for you, such as your
  own locations. Each page has its own set of these.

### Platform web components

````markdown
``` program-list
# Open for registration
location main-hall
```
````

A platform web component is a ready-made part of a page. Registry builds it. This
one shows the programs you have on sale at one location. You choose where it goes
and set its options.

- **Its name** goes after the backticks. A name has no spaces: `program-list`.
- **Its heading** goes on a line that starts with `#` and a space. You can have
  one heading, or none.
- **Each option** goes on its own line: its name, a space, then its value. The
  value is the rest of the line.

Some options take only one kind of value: a number in digits, `yes` or `no`, one
word from a list, or a short name. A short name is how Registry refers to one of
your own things, such as a location. It has no spaces or capitals: `main-hall`,
not `Main Hall`.

This one is invented, to show more kinds of value. There is no `example-list` that
you can use:

````markdown
``` example-list
limit 5
sort date
note Say "hi" at the front desk!
```
````

An option needs no quotes. You can put quotes around the whole value, straight
ones as in a form. If you put one at the start, put one at the end. They are not
shown, so `location "main-hall"` means the same as
`location main-hall`. If you want people to see quotes around the whole value,
write `\"` inside the outer ones:

````markdown
``` example-list
note "\"The best week of the summer!\""
```
````

If you set no options, close the block on the next line:

````markdown
``` program-list
```
````

Each page has its own list of platform web components, and each of those has its
own options. A platform web component cannot go inside a form.

#### The ones there are

| Name | What it shows | Who sees it | Its options |
|---|---|---|---|
| `family-home` | The family's own panels: bookings, events, attendance, waitlist and messages. A student has only bookings and messages | Parents and students who are signed in | None |
| `offer-choice` | The tenant's offers, each with its price and whether it is on sale, to choose the one to take back | Admins | None |
| `offer-take-back` | The offer that was chosen: its price, what it sells, who holds it, and what it means to take it back. It has the one button that is possible, or says why there is none | Admins | None |
| `program-list` | The programs on sale, with lists to filter them and a button to register | Everyone | `location` and `program-type`, each a short name |

Each page takes only some of them. **How to write, and what this page may use**, beside the text box of the
editor, says which, and which of them the page must have. The storefront must have a
`program-list`: without one nobody could register.

A page can hold several program lists, one for each of your locations for example.
Each keeps its own filters, so a choice in one does not change the others. When you
set `location` or `program-type`, the list shows only the programs that fit, and
visitors are not offered that filter. A filter with only one thing to choose is not
shown either.

If a list names a location that has been deleted, the page is shown without that
list. The admin's home page and the list of pages in the editor say so.

### Links

```markdown
[See our classes](/classes), [email us](mailto:hello@example.com),
[call us](tel:+15555550100) or [find us on the map](https://example.com/map).
```

Put the words people see in square brackets. Put the address straight after them
in round brackets, with no space between the two. A web address on its own is not
a link.

| To lead to | Start the address with |
|---|---|
| A page of your own site | `/` |
| Another site | `https://` or `http://` |
| An email | `mailto:` |
| A phone call | `tel:` |

Do not leave out `https://` or `mailto:`. Registry refuses an address such as
`www.example.com` or `office@example.com`. It cannot tell that `example.com` is another site, so it reads
that as a page of your own and does not warn you.

An address cannot hold a space. Write `%20` in its place. If Registry says that an
address holds a hidden character, copy it again from the address bar of your
browser. Some emoji and some languages have such characters.

### Photos

Photos cannot be used yet. Whatever you write for one, you see "Photos cannot be used
yet: leave them out." and the page is not saved.

### No HTML

HTML is the code that web pages are made of, such as `<b>` or `<iframe>`. A page
cannot hold any. Use Markdown for the words, and a platform web component where
Registry has one that does what you need.

To show HTML or any other marks as you typed them, put them between backticks,
or in a block with no name:

````markdown
Write this on the label: `<child's name>, <class>`.

```
Monday      3:30 to 5:00
Wednesday   3:30 to 5:00
```
````

### Limits

| What | The most you can have |
|---|---|
| Characters in a page | 102,400 |
| Fields in a form | 100 |
| Choices in one list | 200 |
| Quotations, lists, links, photos, bold and italics inside each other | 20 |
| Ready-made parts (platform web components) in a page, forms not counted | 20 |
| Mistakes listed at one time | 100 |

### How to fix a mistake

Registry lists every mistake with its line and a message. The message says what
to do.

Fix what is listed, then save again. Some mistakes only come to light
once others are gone.

Below are the messages you are most likely to see, each with an example of a page
that causes it. The words in your message may differ a little, because it names
what you typed. The code at the end of each part is a short name for the mistake.
Give it to whoever helps you.

#### In the text

**HTML**

> A page cannot hold HTML: take it out, and write what you need in Markdown.

<!-- error: html -->
```markdown
Please wear <b>old clothes</b>.
```

Take out the marks between `<` and `>`. Here, write `**old clothes**`.
Code: `html`.

**The name of a value**

> {{Tenant Name}} is not the name of a value: a name holds only small letters, numbers, underscores and dots, as in {{tenant.name}}.

<!-- error: value -->
```markdown
Welcome to {{Tenant Name}}!
```

Write the name exactly as it is in the page's list of values. Code: `value`.

**A value that is not closed**

> This {{ has no }} after it: write a value as {{tenant.name}}.

<!-- error: value -->
```markdown
Welcome to {{tenant.name!
```

Put two closing brackets after the name. Code: `value`.

**A value the page does not have**

> This page has no value called `{{tenant.nam}}`. Did you mean `{{tenant.name}}`?

<!-- error: unknown_value -->
```markdown
Welcome to {{tenant.nam}}!
```

Correct the spelling. If the value is not in the page's list, write the words
yourself. Code: `unknown_value`.

**A list with other numbers than you typed**

> This line would show the number 13 and not 19, because a list counts up from its first number. Write 13 if that is meant, or show the numbers as typed: put a \\ after the number in every line of the list, as in 19\\. June, and a blank line between them.

<!-- error: list -->
```markdown
We meet on:

12. June
19. June
```

To show the dates, write them like this:

```markdown
We meet on:

12\. June

19\. June
```

Code: `list`.

#### In links and photos

**A space in an address**

> This would show as it is typed, because an address cannot hold a space, a bracket or a quotation mark: correct the address, or put a space between ] and ( when no link is meant.

<!-- error: link -->
```markdown
See [our summer camps](/summer camps).
```

Copy the address again from your browser. Here it may be `/summer-camps`.
Code: `link`.

**An address without `https://`**

> An address that starts with www. leads to a page of this site: start it with https:// for another site, as in https://www.example.com/map.

<!-- error: link -->
```markdown
Find us [on the map](www.example.com/map).
```

Write `https://` before the address. Code: `link`.

**A link with no words**

> This link has no words to press: write them between \[ and \], as in \[Our classes\]\(/classes).

<!-- error: link -->
```markdown
Sign up here: [](/classes)
```

Write the words people press in the square brackets. Code: `link`.

**A line that starts with words in brackets and a colon**

> A line that starts with words in brackets and a colon is not shown: it only gives an address to links, and no link uses this one. Write it as Adults: $40, or put \\ before the \[ to show the brackets too, with a blank line between such lines.

<!-- error: link -->
```markdown
Our prices:

[Adults]: $40
```

Write `Adults: $40`. If you have several such lines, leave a blank line between
them, or they run together. Code: `link`.

**The same, with the words in brackets elsewhere on the page**

> This line is not shown: it only gives an address to the words in brackets where they stand on this page, and this is no address. Write it as Kids: $12.50 to show it, with a blank line between such lines, or start the address with / for a page of this site, or with https:// for another.

<!-- error: link -->
```markdown
[Kids]: $12.50

[Kids] pay less.
```

Write `Kids: $12.50`. If you do want a link, `[Kids]: /kids` makes one of every
`[Kids]` on the page. Code: `link`.

**An address that is not allowed**

> A link cannot use this kind of address: start it with https:, http:, mailto: or tel:, or with / for a page of this site.

<!-- error: link -->
```markdown
Read [our handbook](file:///Documents/handbook.pdf).
```

This address is a file on your own computer, so nobody else could open it. Link
to a page on the web. Code: `link`.

**A photo**

> Photos cannot be used yet: leave them out.

<!-- error: image -->
```markdown
![Our kiln](kiln.jpg)
```

> Photos cannot be used yet: leave them out.

<!-- error: unknown_photo -->
```markdown
![Our kiln](kiln)
```

Take out all that was written for it, also when it was
written as HTML. Code: `image`, `unknown_photo`, `link` or `html`, by how it was written.

#### In any block

**A block that is not closed**

> This block is never closed: end it with a line that holds only the marks it starts with, such as ```.

<!-- error: unclosed -->
````markdown
``` form contact "Send"
text-input name "Your name"

We answer within a day.
````

Put three backticks on a line of their own after the last field.
Code: `unclosed`.

**A block whose last line lost a mark**

> The block `family-home` that starts on line 1 has no end, because this line has too few marks: write as many as the block starts with, such as ```.

<!-- error: unclosed -->
````markdown
``` family-home
``

``` program-list
```
````

The mistake is listed on the line with too few marks. Here, type the third backtick.
Code: `unclosed`.

**A block that is not closed before the next one**

> The block `form` that starts on line 1 is not closed above this line: end it with a line that holds only the marks it starts with, such as ```.

<!-- error: unclosed -->
````markdown
``` form contact "Send"
text-input name "Your name"

``` program-list
location main-hall
```
````

The mistake is listed on the line where the second block starts. The message says
where the first one starts, and that is the one to close. Here, put three
backticks on a line of their own after the field. For a block with no name, the
message says only "The block that starts on line 1". Code: `unclosed`.

#### In a form

**The first line of a form**

> Button text needs straight double quotes: write form contact "Send message".

<!-- error: form -->
````markdown
``` form contact Send message
text-input name "Your name"
```
````

Put the words of the button in quotes. Messages about the form's id have the
same code. Code: `form`.

**Text without quotes**

> Text needs straight double quotes: write text-input name "Your name".

<!-- error: field -->
````markdown
``` form contact "Send"
text-input name Your name
```
````

Put the label in quotes. Code: `field`.

**Curly quotes**

> Use straight quotes, as in "Name", in place of curly quotes.

<!-- error: field -->
````markdown
``` form contact "Send"
text-input name “Your name”
```
````

Delete each quote and type it again. Code: `field`.

**A field with no label**

> A field needs a label: add label="..." with the words to show beside it.

<!-- error: field -->
````markdown
``` form camp "Sign up"
select size [small medium large]
```
````

Add `label="T-shirt size"` at the end of the line. Code: `field`.

**A word that needs `=`**

> Write required with = and its value, as in required=yes, or "required" in quotes if you mean the word itself.

<!-- error: field -->
````markdown
``` form contact "Send"
text-input name "Your name" required
```
````

Write `required=yes`. Code: `field`.

**A quiz or a chart**

> Registry does not support charts, quizzes or questions.

<!-- error: unsupported -->
````markdown
``` form camp "Sign up"
multiple-choice-question swim "Can your child swim?" [yes no]
```
````

To let people choose one answer, use a `button-group` or a `select`.
Code: `unsupported`.

**A kind of field that does not exist**

> There is no kind of field called "text-imput": did you mean text-input?

<!-- error: field -->
````markdown
``` form contact "Send"
text-imput name "Your name"
```
````

Correct the first word of the line. A form holds only fields, so put any other
text above or below the block. Code: `field`.

**A list the page does not have**

> There is no list called `@location`. Did you mean `@locations`?

<!-- error: unknown_list -->
````markdown
``` form camp "Sign up"
select place @location label="Where"
```
````

Correct the spelling, or write the choices yourself in square brackets.
Code: `unknown_list`.

**A form the page does not know**

> This page does not read a form called `contatc`, so its answers would be lost. Did you mean `contact`?

<!-- error: unknown_form -->
````markdown
``` form contatc "Send"
text-input name "Your name"
```
````

Correct the form's id. Code: `unknown_form`.

**A field the page does not know**

> This step does not read `town`, so the answer would be lost: take this field out.

<!-- error: unknown_field -->
````markdown
``` form contact "Send"
text-input name "Your name"
text-input town "Your town"
```
````

A step is one page of a task, such as signing up. This one has nowhere to put a
town. Take the field out, or give it an id that the step reads.
Code: `unknown_field`.

**A form that is missing**

> This page needs the form `contact`: add a block that starts with ` ``` form contact`.

<!-- error: missing_form -->
```markdown
# Ask us anything

We answer within a day.
```

The page does not work without this form. Put it back. Code: `missing_form`.

**A field that is missing**

> The form `location` needs a field with the id `name`: add one to it, because its step reads the answer.

<!-- error: missing_field -->
````markdown
``` form location "Save"
text-input street_address "Street"
```
````

Put the field back. You can change its label and its place in the form, but not
its id. Code: `missing_field`.

#### In a platform web component

**An option that is not written correctly**

> An option is its name in small letters, digits and hyphens, then a space and its value: write location main-hall, or put the value in quotes if the : is part of it.

<!-- error: component -->
````markdown
``` program-list
location: main-hall
```
````

Take out the colon. Code: `component`.

**A name with a space**

> Only its name stands on the opening line of a ready-made part (platform web component): a name has no spaces, as in program-list, and a heading and each option go on lines of their own below it.

<!-- error: component -->
````markdown
``` program list
location main-hall
```
````

Write `program-list`. Code: `component`.

**A name the page does not know**

> This page cannot hold a ready-made part (platform web component) called `programs-list`. Did you mean `program-list`?

<!-- error: unknown_component -->
````markdown
``` programs-list
location main-hall
```
````

Correct the name. Code: `unknown_component`.

**An option it does not have**

> The ready-made part (platform web component) `example-list` does not have the option `limits`. Did you mean `limit`?

<!-- error: option -->
````markdown
``` example-list
limits 5
```
````

Correct the option's name, or take the line out. Code: `option`.

**A value that does not fit**

> The option `limit` must be a number of no more than 15 digits, such as 5 or -1.5.

<!-- error: option -->
````markdown
``` example-list
limit five
```
````

Write `limit 5`. Code: `option`.

**A platform web component that is missing**

> This page needs the ready-made part (platform web component) `program-list`: add a block that starts with ` ``` program-list`.

<!-- error: missing_component -->
```markdown
# Spring classes

Wear old clothes!
```

The page does not work without it. Put it back. Code: `missing_component`.

#### When there is too much

| The message starts with | What to do | Code |
|---|---|---|
| `This page is too long to read` | Shorten it | `too_long` |
| `Too many quotes, lists, links, photos or pieces of emphasis` | Look for a long row of `>` signs, or a list whose lines move further and further to the right | `too_deep` |
| `There are too many photos and links in this paragraph` | Put a blank line between some of them | `too_deep` |
| `This page has 20 more mistakes than the 100 told here` | Fix those in the list, then save again. Your number may differ | `too_many` |
| `A page may hold 20 ready-made parts (platform web components)` | Take some out. The line is that of the 21st | `too_many_components` |

## For developers

### Reading and checking a page

```perl
use Registry::PageFormat;
use Registry::PageFormat::Check;

my $document = Registry::PageFormat->parse($source);
my $errors   = Registry::PageFormat::Check->check( $document, $contract );
```

`parse` knows the format. `check` knows what one page may use and must have. They
are separate, so that a contract can come from anywhere. Neither uses the
database, the web framework or the rest of Registry.

**`parse( $source )`** takes the source as a string of characters, not bytes. It
returns a `Registry::PageFormat::Document`, which has:

| Method | Returns |
|---|---|
| `tree` | The page as nested hashes. See [The tree](#the-tree) |
| `errors` | An arrayref of the mistakes in the source, in line order |
| `mistakes` | The object that collected them. Only `check` needs it |
| `nodes( $type )` | A list of every node of that type, in page order, those in the heading and options of a component included |

**`check( $document, $contract )`** returns an arrayref of all the mistakes, in
line order. It includes the document's own, so this is the only list to show.
It changes neither the document nor the contract.

A mistake in a page is always returned, never thrown. Both methods die only when
they are called wrongly: `parse` without a string, `check` without a document or
with a contract that is not valid.

**Show a page only when `check` returns no errors.** The tree of a page with
errors is not safe to show: some of what was refused is left out, and some is
kept as text or in part. A page that would take too long to read is
not read, and has an empty tree. That is a page over the limit of characters, one
with a line more than 200 quotes and lists deep, or one with thousands of photos
and links in one paragraph.

### An error

```perl
{ line => 3, code => 'unknown_value', message => 'This page has no value called ...' }
```

| Key | Holds |
|---|---|
| `line` | The line of the mistake, from 1 |
| `code` | One of the codes in [How to fix a mistake](#how-to-fix-a-mistake) |
| `message` | One or two sentences for the admin. It quotes at most 60 characters of any one thing that was typed. For HTML named like a component in the contract, `check` adds how to write the block |
| `to` | Only when the exact line is not known: the last line it may be on. `line` is then the first |
| `tag` | Only for `html`: the element's name in small letters, if it has one |
| `no_photos` | Only in what `parse` gives, for a mistake with a photo: the message for a page whose contract has no photos, as none has yet. `check` puts it in the place of `message` |
| `lost` | Only when something is missing from the tree, or may be: `form`, `component` or `field` |
| `form` | Only with a `lost` field: the id of its form, if that is known |
| `opened` | Only for a block that is not closed before the next one, or whose end has too few marks: the line where it starts. `line` is then where the next one starts, or the line of that end |

`Registry::PageFormat::Mistakes->with_quotes( \@errors, $text )` gives copies of
the errors, each with a `quote`: up to 60 characters of its line, for a reader who
sees no line numbers. An error on a blank line has none. A quote is what was
typed, so escape it.

CommonMark loses count of lines in a paragraph or heading, for example after a
code span that runs over two lines. Then every error and node in that paragraph
or heading has a `to`.

`check` uses `lost` to avoid a second error for one mistake. If a block could
not be read, no form or component is reported as missing, since it may be that
one. So a page can show a new `missing_` error once the others are fixed. For the
same reason, a missing name is not reported when another error already suggests
it.

`parse` and `check` each tell the first 100 errors at most. When there are more,
one last error with the code `too_many` says how many are left out. `check` counts
those that `parse` left out, so its list never has two of these. When none is left out,
`check` tells the same message only once for a line.

CommonMark leaves link definitions, such as `[map]: /find-us "Our map"`, out of
its tree. An author who writes `[Adults]: $40` would lose the words, so a
definition that no link or photo uses is an error with the code `link`, on the
line where it starts. So is the second one of a name, because links use the
first.

One that a link uses must give an address that starts with `/`, `#`, `?`,
`https:`, `http:`, `mailto:` or `tel:`, because in `[Kids]: $12.50` the words
after the colon would be lost too. One that only photos use must give a photo's
name. If not, the definition has the error, and what uses it has none for
the address; a link in a photo's description still has its own. The rest
of a right one's address, and its title, are checked where the link stands. `Registry::PageFormat::Definitions` finds them by asking
CommonMark about marked copies of the page.

### Hints

`Registry::PageFormat::Hints->of( $document, $source )` gives what a page without a
mistake may show otherwise than its writer meant: lines that begin with a pasted
bullet, rows of a table that run together, and indented lines, which show in a grey
box. Each hint is a hash like an error, with the code `bullet`, `row` or `indent`, and
there are ten at most. A hint refuses nothing. The page editor shows them after a save
and at the top of a preview.

### The tree

Every node has a `type` and a `line`, and sometimes a `to`. The types and their
other keys:

| Type | Holds |
|---|---|
| `document`, `paragraph`, `block_quote`, `item`, `emph`, `strong` | `children` |
| `heading` | `children`, `level` |
| `list` | `children`, `ordered` (1 or 0), `start`, `tight` |
| `link` | `children`, `url`, `title` |
| `image` | `children` (the description, with no link or image in it), `photo` (its name), `title` |
| `text`, `code`, `code_block` | `text` |
| `value` | `name` |
| `softbreak`, `linebreak`, `thematic_break` | Nothing more |
| `form` | `id`, `submit` (the button's text), `fields` |
| `component` | `name`, `heading`, `options` |

The parser copies only these types out of CommonMark's tree. Anything else is an
error with the code `unsupported`, so a new version of CommonMark cannot bring
something new into a page.

Everything that was typed is in the tree as plain characters: text, labels,
addresses and titles. Any of it may hold `<`, `&` and quotation marks. **Escape
all of it when you write HTML, in attributes too.**

`tight` is 1 when no blank line stands between the items of a list, or between the
parts of one item: write the paragraphs in such a list without `<p>`. A
`softbreak` is a line break in the source, shown as a space. A `linebreak` is one that people see. A `url` starts
with `https:`, `http:`, `mailto:` or `tel:`, in capitals or not, or is an address
on this site. That one may lack its `/`, as in `classes`, `#top` or `example.com`.

A `title` is the text in quotes that Markdown allows after an address, as in
`(/classes "Spring classes")`. It cannot hold a `{{value}}`.

**A field of a form** is a hash with `line`, `kind`, `id` and a key for each part
it was given, named as in [Every kind of field](#every-kind-of-field).
These differ from what was typed:

- `choices` is an arrayref of `{ value, label }`. For `@time_zones` there is no
  `choices`, but a `list` that holds `time_zones`.
- `required`, and the default of a `checkbox`, are 1 or 0.
- The default of a `select-multi` is an arrayref.
- A `slider` always has a `step`.

Numbers, days and times are text, just as they were written.

**The heading of a component** is an arrayref of `text` and `value` nodes, or
undef. **Each of its options** is `{ line, name, text, parts }`: `text` is the
value as it was typed, without the quotes around it, and `parts` is the same as
`text` and `value` nodes.

### The contract

```perl
my $contract = {
    values => ['tenant.name'],
    lists  => ['time_zones'],
    photos => ['pottery-wheel'],
    forms  => {
        location => {
            required => 1,
            fields   => { name => { required => 1 }, time_zone => {} },
        },
    },
    components => {
        'example-list' => {
            required => 1,
            options  => {
                limit => { type => 'number', required => 1 },
                sort  => { type => 'one_of', choices => [ 'date', 'name' ] },
                note  => { type => 'text' },
            },
        },
    },
};
```

This contract, like its `example-list`, is invented. Those in use are in
[the theme](#a-contract-in-a-theme).

**What is not listed is not allowed.** Every part can be left out, and an empty
contract allows only ordinary Markdown with no photos.

`required` means that the page must have the thing. On a field it also means that
people must answer: the page marks it as required, whatever its line says, because
its step refuses a blank. For any other field that is the author's `required=yes`.

The types of an option:

| Type | The value must be |
|---|---|
| `text` | Anything. This is the type when none is given, and the only one that may hold a `{{value}}` |
| `number` | No more than 15 digits, such as `5` or `-1.5` |
| `yes_no` | `yes` or `no` |
| `one_of` | One of the `choices`, which it must have |
| `record` | The short name of a record: any text of one line that can be seen, of no more than 200 characters, such as `main-hall` or `st._mary's_hall`. `check` does not look whether the record exists, but [`save_p`](#saving-a-page) does |

A key that a contract does not take makes `check` die, so a misspelling there is
found at once. So does a name that no page can use:

| Name of | May hold |
|---|---|
| A value | Small letters, digits and underscores, in parts joined by dots. Each part starts with a letter: `tenant.name` |
| A list | Small letters, digits and underscores, starting with a letter: `time_zones`. Leave out the `@` |
| A photo | Small letters, digits and single hyphens: `pottery-wheel` |
| A form or a field | Letters, digits, hyphens and underscores, starting with a letter, 64 at most: `time_zone` |
| A component | Small letters, digits and single hyphens, starting with a letter: `program-list`. Not `form` or `markdown-ui-widget` |
| An option | Small letters, digits and hyphens, starting with a letter: `max-items`, not `max_items` |

### Themes

A theme is one numbered set of pages, with all that belongs to them. Version 1 is
the only one so far. It holds:

| What | Where |
|---|---|
| Its pages | `themes/1/pages/<workflow>/<step>.md` |
| The contract of each page, and the list of its platform web components | `lib/Registry/Theme/V1.pm` |
| The code of each platform web component | `lib/Registry/Theme/V1/<Name>.pm` |
| The HTML of each platform web component | `themes/1/components/<name>.html.ep` |

A page has the name that its `.ep` file would have:
`location-management/location-details`. A name holds small letters, digits,
hyphens and underscores. A page cannot be called `index`, because Registry looks
for that one as an `.ep` file.

`Registry::Theme` reads a version:

```perl
use Registry::Theme;

my $theme = Registry::Theme->version( Registry::Theme->newest );
my $page  = $theme->page('location-management/location-details');    # { name, document, contract }
```

| Method | Returns |
|---|---|
| `Registry::Theme->version( $number )` | That version. It dies if there is none |
| `Registry::Theme->newest` | The highest number |
| `Registry::Theme->numbers` | The numbers of all versions, in no order |
| `Registry::Theme->shipped_page_names` | The names of all pages, in any version |
| `number` | This version's number |
| `root`, `namespace` | Where this version was found: the folder that holds `1/`, and the name its class starts with. Given to `version`, `newest`, `numbers` and `shipped_page_names` as `root => ..., namespace => ...`, they lead to another theme, which is how the tests use their own. The default is Registry's |
| `page_names` | The names of this version's pages |
| `page( $name )` | The page, or undef if there is none of that name |
| `source( $name )` | The text of the page, as characters, or undef if there is none of that name. The editor opens it, and stores it again when an admin goes back to it |
| `contract( $name )` | The page's contract, with what the theme adds to it, or undef |
| `component( $name )` | The platform web component's object, or undef |
| `component_file( $name )` | The path of its HTML, or undef |
| `read_source( $name, $text )` | `( $errors, $page )` for a text that is not the theme's own, such as a tenant's, checked against this version's contract for that page. `$page` is undef when there are errors. It dies if this version has no such page |

**Parts of two versions are never mixed.** A page gets its contract and its
platform web components from its own version.

**A version stays for good.** Once a release has shipped a version, it is never
taken out, and the numbers have no gaps. `t/unit/theme.t` finds a gap, but not that
the newest version is gone, so that is for whoever reviews a change. A tenant's own
pages are made from one version, and need it wherever the tenant goes. See
[ADR 009](../decisions/009-a-tenant-can-leave.md).

**Some parts are not in the theme yet:** the layouts, the base styles, the scripts
of platform web components and the shipped workflows. A second version would share
them with the first, so a change for one would change the other. They must join
the theme before the first upgrade.

When a version is loaded, `Registry::Theme` checks its contracts and platform web
components, and dies for the first fault. The application loads the newest version
when it starts. A page's text is read and checked when it is first asked for, and
one with a mistake dies with its name, line and message. `t/unit/theme.t` checks
every shipped page, so such a page does not pass the tests.

Each process keeps what it has read, and every request gets the same objects.
Never change them. Restart the server to see a change in the text of a shipped
page. [A tenant's own page](#a-tenants-own-page) needs no restart.

### A contract in a theme

`Registry::Theme::V1->contracts` returns the contract of each page, by the page's
name. It holds [what `check` takes](#the-contract), and seven keys that `check`
does not know:

| Key | Holds |
|---|---|
| `title` | Text for the browser's title when the page has no `#` heading. The `workflow` layout shows it as the heading too. Every contract needs it |
| `layout` | `workflow` for a step of a workflow, or `app` for any other page. Every contract needs it |
| `description` | A line that the `workflow` layout shows under the heading. Leave it out for none |
| `frame` | `contained`, which is the default, or `full` for a page as wide as the window, with the background of a landing page. Only the `app` layout can be that wide: `workflow` keeps the page at its own width |
| `data` | Code that turns what the step prepared into what the page shows |
| `example` | Code that gives what the step would prepare, for nobody real. A contract with `data` needs it |
| `describe` | What the editor tells an admin about the page. Every contract needs it |

This is the contract of the location form:

```perl
'location-management/location-details' => {
    title  => 'Location details',
    layout => 'workflow',
    values => ['location.heading'],
    lists  => ['time_zones'],
    forms  => {
        location => {
            required => 1,
            fields   => {
                ( map { $_ => { required => 1 } } qw(name time_zone) ),
                ( map { $_ => {} } qw(street_address city state postal_code country unit capacity) ),
            },
        },
    },

    describe => {
        page   => 'Adding or changing a location',
        values => { 'location.heading' => 'The heading: "New Location" or "Edit Location".' },
        lists  => { time_zones => 'The time zones to choose from.' },
        fields => {
            location => {
                name           => 'What the location is called, such as Main Hall. No two locations can have the same name.',
                time_zone      => 'The time zone of the location. Its class times are shown in this time zone.',
                street_address => 'The street and the number of the building.',
                unit           => 'The part of the building, such as a floor, a suite or a room number.',
                city           => 'The town or city.',
                state          => 'The state, province or region.',
                postal_code    => 'The postal code, which is the ZIP code in the United States.',
                country        => 'The country. Ask for it if you have locations in more than one.',
                capacity       => 'How many people there is room for, as a whole number.',
            },
        },
    },

    # What Registry::DAO::WorkflowSteps::LocationDetails prepares. A blank answer of a new location is
    # none, so that the page's default is shown. The others are what someone typed who comes back.
    data => sub ($step_data) {
        my @answers = grep { $step_data->{editing} || length $step_data->{$_} }
            qw(name time_zone street_address city state postal_code country unit capacity);
        return {
            values => { 'location.heading' => $step_data->{editing} ? 'Edit Location' : 'New Location' },
            lists  => { time_zones => [ map { { value => $_, label => $_ } } @{ $step_data->{time_zones} } ] },
            fields => { location => { %$step_data{@answers} } },
        };
    },

    # The same for nobody real: a new location, with an address that is invented and the time zones there are.
    example => sub ($db) {
        return {
            editing        => 0,
            time_zones     => Registry::DAO::Location->time_zones($db),
            name           => 'Sample Hall',
            time_zone      => 'America/New_York',
            street_address => '1 Example Street',
            unit           => 'Room 2',
            city           => 'Sampleville',
            state          => 'NY',
            postal_code    => '00000',
            country        => 'USA',
            capacity       => 20,
        };
    },
},
```

`describe` holds the page's name and up to three kinds of sentences:

| Key | Holds |
|---|---|
| `page` | What people call the page. The list of pages and the editor show this name |
| `values` | `{ $name => $sentence }`, one for each of the contract's `values` |
| `lists` | `{ $name => $sentence }`, one for each of its `lists` |
| `fields` | `{ $form => { $field => $sentence } }`, one for each field of each form, also of a field that the shipped page leaves out |

An admin who writes no code reads these sentences beside the text box. So say what
a thing is, not what type it has. A sentence that is missing or blank stops the
application from starting. So does one for something that the contract does not
have.

`data` gets the hash that the step's `prepare_template_data` returned. It gives a
hash with any of these keys, and any other key is an error:

| Key | Holds |
|---|---|
| `values` | `{ $name => $text }` |
| `lists` | `{ $name => [ { value => ..., label => ... } ] }` |
| `fields` | `{ $form => { $field => $answer } }`: the answers so far |
| `photos` | `{ $name => $address }` |

- A value, list or photo that the page uses and `data` does not give is an error
  when the page is shown.
- An answer takes the place of the page's default, even a blank one. So for a new
  record leave the blank ones out: then the defaults are shown. Do give those that
  are not blank, because someone may come back to the form from a later step.
- Give the answer of every field of the form that has one, also of a field that
  the shipped page leaves out. [The note](#the-note) needs it.
- An answer that is no longer in its list is shown first, marked "(current)", so
  that saving the form does not change it.
- A default that is not in its list counts as none, so a `select` starts on
  "Choose one".

`example` gets the tenant's `$db` and returns the same hash as the step's
`prepare_template_data`, with everything about a person invented. `data` turns it
into the page as usual. It is asked only when the page that `page_for` gives has
`is_example`. [The preview](#how-a-preview-is-made) sets that, and no request can. The
application does not start when a contract has `data` and no `example`.

The theme adds two things to each contract:

- The value `tenant.name`, which every page may use, and the sentence that
  describes it.
- The options of each platform web component, which come from its class. A
  contract says only `components => { 'program-list' => { required => 1 } }`, and
  may not hold `options`.

A field cannot have a name that the workflow controller keeps for itself. See
[Names that a field cannot have](#names-that-a-field-cannot-have).

### How a page is shown

`Registry::Plugin::Pages` adds the template handler `page`, and these helpers:

- `$c->page_for( $name )` returns the page that this request's tenant sees under
  that name, or undef: `{ name, document, contract, theme, revision }`. `theme` is
  the version it comes from. `revision` is the id of
  [the tenant's own page](#a-tenants-own-page), or undef for a shipped one. A name
  that no version ships gets undef without a query, so error pages work without a
  database.
- `$c->page_answers( $page, $step_data )` returns the answers that its forms hold.
- `$c->page_state( $name )` returns [what an admin is told of a
  page](#what-an-admin-is-told). `$c->pages_needing_attention` returns the pages
  that have a problem, and `$c->own_pages_told( $pages, $when )` says in words
  what visitors get of the tenant's own pages: `now`, once a button is `pressed`, or
  `also`, besides the page that is saved.
- `$c->mistake_told( $message )` returns the message of a mistake as escaped HTML, with
  what stands between its backticks as code.

Controllers call `render( template => $name )` as before.
`Registry::Controller::render` asks `page_for` first. If there is a page, the
`page` handler shows it, and an `.ep` file of that name is not used. The exception
is a caller that names another handler. If there is no page, the `.ep` file is
shown. A route whose action is only a callback, as some tests add, has no
`Registry::Controller`: it must give `handler => 'page'` itself.

`Registry::PageHtml` writes the HTML from the page's tree. Every word that was
typed, and every value, is escaped.

**What the handler reads from the stash:**

| Key | Holds |
|---|---|
| `action` | The address that the page's forms are sent to: a path of this site. A page with a form needs it |
| `step_data` | What the step prepared. The contract's `data` gets it |
| `errors` | An arrayref of errors to list on the page |
| `run` | The workflow run. The forms then carry [the note](#the-note) |
| `refused` | Only for [a refused form](#a-refused-form) |

`Registry::WorkflowScreen` gives all of these for the page of a step. Any other caller must
pass `action` itself, and `step_data` if the contract's `data` reads it.

**What a step's data can do to a page.** The step's `prepare_template_data`
returns a hash. `Registry::WorkflowScreen` gives it to a page in one of two ways:

- **A page of the theme** gets all of it under one key, `step_data`. Only the
  contract's `data` and the platform web components read it. Nothing in it becomes
  a variable or a setting of the page.
- **An `.ep` page** gets each entry as a variable of its own, and nothing more.
  `Registry::WorkflowScreen` leaves out an entry whose name is no name for a variable, one
  whose name the renderer or the screen keeps for itself, such as `layout`,
  `action` or `current_user`, and one whose name is in the stash already.

For both, `Registry::WorkflowRunner->page_data` first takes out `_not_found`,
`_section`, `resume_run_ids` and `status` if the run's own data has an entry of
that name. Those names direct the controller, so only the step may give them.

**The heading is shown once.** The first `#` heading that is not inside a list or
a quotation is the page's title.

- The `workflow` layout prints the title above the page, so the page leaves it
  out.
- The `app` layout prints none, so the heading stays where it was written. A page
  with this layout needs a `#` heading, or it has no `h1`.
- Any other `#` heading becomes an `h2`, so a page has one `h1`.

`Registry::PageHtml` is told which of these it is by `title_is_shown`.

**HTMX.** A request from HTMX gets the page without its layout, as an `.ep` page
does. The heading is then in the page, whatever the layout. Only the answer to a
refused form leaves it out, because it goes under the heading that is there
already.

The page and its fragment have the same address. So every answer names HTMX's
headers in `Vary`, or a browser that goes Back could show the fragment it kept as
if it were the whole page.

**The CSRF field is not in the page.** A hook in `Registry.pm` puts it into every
form of every answer, also into the form of a platform web component.

**Who may see a page** does not depend on the page. The handler is added with
`add_page_handler`, so a name in `%Registry::Guard::PAGE_AUTHORITY` is checked as
it is for an `.ep` page.

### A tenant's own page

**Where it is.** Two tables hold it, and every tenant has both in its own schema.
The platform is a tenant too, with the schema `registry`.

`theme_pages` has one row for each time a page was saved, which is called a
revision. A row is never changed.

| Column | Holds |
|---|---|
| `id` | The revision's id |
| `page` | The page's name, such as `tenant-storefront/program-listing` |
| `source` | The text, as it was typed |
| `base_version` | The version of the theme that the page was made from |
| `saved_by` | The id of the user who saved it. That user may no longer exist |
| `saved_at` | When |

`theme_settings` has one row:

| Column | Holds |
|---|---|
| `version` | The version of the theme that the tenant is on |
| `is_own` | Whether the tenant's own pages are shown |

`Registry::DAO::ThemeSettings->of( $db )` returns the settings, with `version` and
`is_own`. A tenant without the row is on version 1, with `is_own` false.
`Registry::DAO::ThemeSettings->save( $db, { version => 1, is_own => 1 } )` stores
them.

They are in the tenant's schema because a tenant must be able to leave for an
install of its own and take along what it made and chose. See
[ADR 009](../decisions/009-a-tenant-can-leave.md).

**Which page is shown:**

| `is_own` | The tenant | People see |
|---|---|---|
| False | Has saved the page, or not | The shipped page of `version`. What was saved is kept |
| True | Has a revision of the page with this `version` as its `base_version` | The newest such revision |
| True | Has none | The shipped page of `version` |

In three cases it is another page:

- The newest revision has errors, because its contract changed or it was not
  stored with `save_p`. The shipped page is shown, not an older revision. The log has
  one line about it for each revision and process.
- `version` has no page of this name, though another version has. Then neither a
  shipped page nor the tenant's own is shown, but the `.ep` file of that name.
- `version` is not in this release. The shipped page of the newest version is
  shown, and the log says so once per process.

**When it is seen:** at the next request, in every process. Each request asks for
the newest revision. Its text is read and checked once per process, and the result
is kept. Each process keeps pages whose texts have 500,000 characters in all, of all
tenants together. The oldest goes first.

#### What an admin is told

`$c->page_state( $name )` returns `{ state, errors, visitors_see, is_original,
nobody_registers }`. The list of pages says it in words:

| `state` | When | The list says |
|---|---|---|
| `shipped` | The tenant has no revision of the page, or the newest has the text of the shipped page | "Not changed", or, with a revision, "Back to the original page" |
| `own` | Visitors see the tenant's page | "Changed by", with a name and a time |
| `kept` | The tenant has its own page, but `is_own` is false | "You have your own version. Visitors see the original" |
| `attention` | `is_own` is true, and the newest revision has a mistake or names a record that is gone | "Has a problem", the first error, and `visitors_see` |

Only `attention` fills in the other keys:

- `errors` has all the errors, each with the `quote` of its line.
- `visitors_see` is "Visitors see the original page" or "Visitors see this page
  without that part". `is_original` is true for the first.
- `nobody_registers` is true when each `program-list` on the page names a record that
  is gone. The list then says "Nobody can register on this page." too.

The admin's home lists the pages in this state. A page whose workflow the tenant may
not run now is marked "Nobody can open this page now, because your plan does not include it."

`Registry::DAO::ThemePage->missing_records( $db, $page )` finds the records that are
gone. `page_state` asks it each time, because a page that was right yesterday may name
what is gone today.

#### Saving a page

```perl
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;

# $db is a connection to the tenant's schema: $dao->connect_schema($slug)->db
my $settings = Registry::DAO::ThemeSettings->of($db);
my $newest   = Registry::DAO::ThemePage->current( $db, $name, $settings->version );    # when the page is opened

Registry::DAO::ThemePage->save_p( $db, {
    page         => $name,                             # tenant-storefront/program-listing
    source       => $text,
    base_version => $settings->version,
    saved_by     => $user_id,
    opened       => $newest ? $newest->id : undef,
    make_own     => 1,
} )->then( sub ($result) {
    if    ( $result->{errors} ) { ... }                # nothing was stored
    elsif ( $result->{newer} )  { ... }                # somebody else saved, and nothing was stored
    else                        { $result->{page} }    # the newest revision now
} );
```

It gives a promise, because [the text is read in another
process](#reading-a-text-from-a-browser). The promise has one of four answers:

| Answer | Meaning |
|---|---|
| `{ errors => [ ... ] }` | The page has mistakes, or cannot be saved now. Nothing was stored |
| `{ newer => $revision }` | Somebody saved this revision after the page was opened. Nothing was stored |
| `{ page => $revision }` | It is stored. If the newest revision had the same text already, this is that one |
| `{ page => undef }` | The text is that of the shipped page, and there is no revision. Nothing had to be stored |

| Key | Holds |
|---|---|
| `source` | The text, as characters and not bytes. It is stored with `\n` as its only line end |
| `base_version` | The tenant's `version`. A page saved with another one is stored and not shown |
| `opened` | The id of the newest revision there was when the page was opened, or undef if there was none. This is how a save by somebody else is noticed, so the key is needed even when it is undef |
| `make_own` | True to show the tenant's own pages from now on. It can be left out |

**What it does, in order:**

1. It checks the call, whether the page exists, its length and its characters.
2. It reads the text in another process, within a limit.
3. It looks for the records that the page names.
4. It opens a transaction and takes the tenant's lock.
5. If the newest revision, or without one the shipped page, has the same text, it
   stores nothing. So Save pressed twice is no mistake.
6. It compares the newest revision with `opened`.
7. It counts the saves of the last hour.
8. It stores the revision and, with `make_own`, sets `is_own`.

**The lock** is one for each tenant, so two saves cannot both pass step 6 or 7. A save
waits for it 5 seconds at most, because the server waits with it.

**The limit** is 60 saves an hour, for all pages of the tenant together. A text that
the page had before, or the shipped one, can be saved until there are 120, so that an
admin can still go back.

**The promise is rejected,** and nothing is stored, when:

- the call is wrong: a key is missing or unknown, `saved_by` is not a uuid, `opened`
  is not a revision of this page, there is no version `base_version`, or `$db` has a
  transaction open
- the process that reads the text dies
- the lock is not free in time, or the database fails

`$db` can do only one save at a time.

| Other methods of `Registry::DAO::ThemePage` | Return |
|---|---|
| `current( $db, $name, $base_version )` | The newest revision made from that version, or undef |
| `revision( $db, $name, $id )` | The revision of this page with this id, or undef, also for an id that is no uuid |
| `revisions( $db, $name, $most )` | An arrayref of the `$most` newest revisions, newest first, whatever version they were made from. Without `$most`, all |
| `saves( $db, $name, $most, $original )` | The same without the texts, for a list: `{ id, saved_by, saved_at, is_original, number }`. `is_original` says whether its text is `$original`, and `number` counts all versions of the page from the oldest, which is 1 |
| `number_of( $db, $revision )` | That number of one revision |
| `missing_records( $db, $page )` | An arrayref of errors, one for each option that names a record the tenant does not have, with the line of the option. `$page` is what `read_source` or `page_for` gives |
| `records( $db, $kind )` | The tenant's records of this kind, `location` or `program-type`, by name |

A revision is an object with a method for each column of `theme_pages`.

**To restore a page,** save its old text again. This adds a revision, and the history
stays:

```perl
my $old = Registry::DAO::ThemePage->revision( $db, $name, $id );
Registry::DAO::ThemePage->save_p( $db, {
    page         => $name,
    source       => $old->source,                      # $theme->source($name) for the shipped page
    base_version => $settings->version,
    saved_by     => $user_id,
    opened       => $newest->id,
} );
```

**The errors** are [as `check` returns them](#an-error), and six more. The last three
are about the whole page and have no `line`:

| Code | Cause |
|---|---|
| `unknown_page` | `base_version` has no page of that name |
| `unreadable` | The source holds a character that PostgreSQL does not store as text, such as a zero byte |
| `unknown_record` | An option names a location or a program type that the tenant does not have. The message gives the short name to type: that of the record with this name, the nearest one, or some of those there are. This is looked for only when the page has no other mistake |
| `too_slow` | The text takes too long to read |
| `busy` | Too many texts are waiting to be read |
| `too_many_saves` | The tenant saved too often in the last hour. The message says in how many minutes it can try again |

**What `save_p` does not do:** it does not ask who is saving. Whoever calls it checks
that first.

**Only the step of the page editor may call it,**
`Registry::DAO::WorkflowSteps::PageEditor`. It asks again whether the person is an
admin of the tenant. `t/security/theme-page-is-text.t` fails when any other file in
`lib`, `templates` or `themes` does.

### Reading a text from a browser

A text can be written so that reading it takes minutes. One server process answers all
tenants, so it must not wait. `Registry::PageReader` reads the text in a process of
its own, which can be stopped.

**Read a text from a browser there before you read it anywhere else.** After that you
may read it in the server too, as `save_p` does.

```perl
Registry::PageReader->read_p(
    [ { version => 1, name => 'tenant-storefront/program-listing', source => $text } ],
    { tenant => $slug },
)->then( sub ($answers) { $answers->[0]{errors} } );    # as read_source gives them; [] for a right page
```

- **It can read several texts in one call.** The answers come in the same order. Each
  text gets its own process.
- **The limits** for each text are 0.5 seconds of processor time and 5 seconds by the
  clock.
- **The line.** Two calls are read at a time, and one of each tenant. Behind them
  3 calls of one tenant can wait, and 20 in all.
- **Two errors are its own:** `too_slow` for a text that reached a limit, and `busy`
  for every text of a call that finds the line full.
- **The promise is rejected** when the call is wrong, when no process can start, and
  when one dies of anything but a limit. The reason never holds any of the text.
- **With `tree => 1`** beside `tenant`, the answer to a page without a mistake has its
  `tree` too. `page_of( $name, $tree )` of the theme makes the page of it, so the
  server does not read the text again.
- **With `hints`** if there are any: see [Hints](#hints).

A browser sends `\r\n` at the end of a line, and pages are stored with `\n`.
`Registry::PageReader->with_lf($text)` changes that. `read_p` and `save_p` do it
themselves. Call it wherever else you count, compare or cut a text from a browser.

### What the editor says a page may use

`Registry::Theme::Help->of( $theme, $name, $records )` returns what stands beside the
text box: `{ values, lists, fields, components }`. Each is a list of
`{ name, describe, example, required }`.

| Of | `describe` comes from | `example` is |
|---|---|---|
| A value | The contract's `describe` | The value in its brackets |
| A list | The contract's `describe` | A `select` with this list: the shipped page's line, if it has one |
| A field | The contract's `describe` | The shipped page's line. If the page leaves the field out, a `text-input` |
| A platform web component | `describe` of its class | Its block with only the options it must have, because any other may leave it with nothing to show |

A value has a `note` too, which says where it can stand. A field has the id of its
`form`. A platform web component has `options`: the same four keys for each, with a line
to add to the block as the `example`.

`$records` is what the tenant has, `{ location => [ { name, slug }, ... ],
'program-type' => [ ... ] }`, in the order to offer it. An option that names a record
takes its example from there. Its example is undef when the tenant has no record to
name. One that names a location has a `note` when the page can name others too.

`Registry::Theme::Help->writing` returns how to write a paragraph, a heading and so on,
the same for every page: `{ name, describe, example }` each.

`Registry::Theme::Help->typed($slug)` returns a short name as it must be typed in a
page, or undef if no page can name it.

### How a preview is made

The editor's form has a second button. It sends the same fields, and the role to see the
page as, with `POST /page-editor/preview` into the frame below the text box.
`Registry::Controller::PagePreview` answers with the page. It is no step of the workflow:
it needs no run and stores nothing. The frame is hidden until the button is pressed.

- **Who may ask:** an admin of the tenant who may start `page-editor`, with a good token.
  Only the roles that can open the page are offered, and any other is refused.
- **The text is read as a save reads it:** by `Registry::PageReader` with `tree => 1`, in
  the same line. A mistake is listed in the frame.
- **Nobody in it is real.** The page has `is_example`, so contracts and platform web
  components give their `example`. `current_user` is an invented person whose id is new
  each time, or nobody for a visitor. Programs, locations and prices are the tenant's own.
- **The session of the admin stays as it is.** An offer to set up a passkey waits for
  their next page.
- **Their role is `registry.made_up_role`** in the stash, only while the page is written.
  The helper `tenant_role`, which otherwise asks the database, believes it. So only this
  controller may set it: whoever else could would have any role they like. No request can,
  and `t/controller/page-preview.t` fails when another module names it.
- **Links have no address.** A sandbox does not stop them, so `href` is taken out of
  every `a` and `area`.
- **Everybody waits while a page is written,** because one process serves all tenants. A
  page with twenty program lists and two hundred sessions takes over a second. So a
  tenant may ask for ten previews in a minute, all its admins together. After that the
  frame says to wait. `Registry::Middleware::RateLimit` counts them, and the controller
  asks it before it reads or writes anything. The text itself is read elsewhere, one of
  each tenant at a time. Saves and pages put back have a limit of 20 in a minute,
  whatever comes of them. A step says so with `most_in_a_minute`, and `Registry::WorkflowRunner`
  asks the limiter, whoever submits the form.

**Two answers have headers of their own.** `registry.frame` in the stash says which:

| Answer | `registry.frame` | Headers |
|---|---|---|
| The editor with a page in it | `around` | The usual policy, and it may hold a frame of this site |
| Whatever the preview answers, a refusal too | `inside` | `sandbox` before the usual policy, `X-Frame-Options: SAMEORIGIN` and `Cache-Control: no-store` |

With `sandbox`, the preview runs no script and sends no form, also outside the frame.
Every other page keeps `X-Frame-Options: DENY`. What the frame says when there is no page
to show is in `templates/page-editor/preview.html.ep`.

### A refused form

When a step refuses a form of a converted page, the answer to the POST is the page
itself, with status 200. It holds everything that was typed. Nothing that was
typed is kept on the server for this, and there is no redirect. An `.ep` page
still redirects, or under HTMX answers with its fragment. Either way it shows what
is stored.

The step returns its errors:

```perl
return {
    errors       => [ 'Location name is required', 'Capacity must be a positive integer' ],
    field_errors => { name => 'Location name is required', capacity => 'Capacity must be a positive integer' },
};
```

- `errors` is the list that the page shows above its first form, or at its top
  when it has no form block. `_validation_errors` is read in the same way. An
  error in it can be text, or `{ field => ..., message => ... }`.
- `field_errors` says which field each error belongs to. The page shows it below
  that field. An error with a `field` in `errors` or `_validation_errors` is shown
  there too. Any other error is only in the list.
- `_render_refusal` puts these together with what was typed, under `refused` in
  the stash.

**A file must be chosen again.** A browser does not let a page fill in a
`file-input`, so the page says so beside the field.

**Back or a reload can send the refused form again,** because the page is the
answer to a POST. For most steps this does no harm: the form is refused again. A
step that charges or books needs its own decision before its page is converted.

A refusal of a GET still redirects. Stripe sends people back with one.

### The note

Some steps take an answer that was not sent for a blank one, and erase what is
stored. But a page may leave out any field that its contract does not require. So
each form of a workflow page carries a note of which fields it showed, in a hidden
field called `_page_note`.

`Registry::FormNote` writes the note and reads it. It holds:

| Key | Holds |
|---|---|
| `run` | The id of the workflow run |
| `page` | The page's name |
| `form` | The form's id |
| `fields` | The ids of the fields that the form showed |
| `version` | The theme's version |
| `revision` | The id of the tenant's own page in `theme_pages`, or nothing for a shipped page |

The note is signed with the application's secret. A person can read it, but a
changed note counts as none.

Before the step runs, `note_sent` of `Registry::WorkflowRunner` opens the note.
It must be for this run and for a form of this page. Then `add_unshown` looks at
each field of the contract:

| The field | What the step gets |
|---|---|
| Was sent | What was sent |
| Was shown and not sent, such as a box that is not ticked | Nothing: it was left blank |
| Was not shown, and is not `required` in the contract | The answer that the contract's `data` gives for it now, if there is one |

Without a good note nothing is filled in, and the form is still accepted. That is
so for a form that was loaded before its page was converted.

### Names that a field cannot have

`server_owned` in `lib/Registry/WorkflowRunner.pm` drops some names from what a
form sent and from what the note filled in. They belong to the server. Some say
who is asking or what is owed, such as `user`, `tenant` and `subscription`.
Others are what a step returns to say what happens next, such as `redirect`,
`stay`, `next_step`, `errors`, `field_errors` and `template_data`. The whole list
is in that method.

**A field in a contract may not have one of those names.** Nothing warns you: the
field is shown, and its answer never reaches the step.

Three more kinds of name lose an answer on the way:

- `csrf_token` belongs to the hook that adds it.
- `status` and `resume_run_ids` direct the controller. An answer that the run
  keeps under one of these is taken out of what the page gets.
- The names in `@TRANSIENT_KEYS` in `lib/Registry/DAO/WorkflowRun.pm`, such as
  `data`, are not stored when a step returns them. The plain
  `Registry::DAO::WorkflowStep` returns all that it was sent.

### Writing a platform web component

A platform web component is a class, a template and an entry in the theme. This
one shows a note. Its class is in `lib/Registry/Theme/V1/StaffNote.pm`, and its HTML
in `themes/1/components/staff-note.html.ep`:

```perl
# ABOUTME: The platform web component staff-note, which shows a note to staff and admins.
# ABOUTME: Its HTML is in themes/1/components/staff-note.html.ep.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Registry::Theme::V1::StaffNote :isa(Registry::Theme::Component) {
    method name     { return 'staff-note' }
    method describe { return 'A note that only staff and admins see.' }
    method roles    { return [ 'staff', 'admin' ] }
    method options  { return { says => { required => 1, describe => 'What the note says.' } } }

    method data    ( $db, $options, $request ) { return { reader => $request->{person}{name} } }
    method example ( $db, $options, $request ) { return { reader => 'Sample Person' } }
}

1;
```

```perl
%# ABOUTME: The HTML of the platform web component staff-note.
%# ABOUTME: Registry::Theme::V1::StaffNote gives it the reader's name.
% if (defined $heading) {
%= tag "h$heading_level" => $heading
% }
<p><%= $reader %>, please note: <%= $options->{says} %></p>
```

Add the class to `components` in `lib/Registry/Theme/V1.pm`. Then name the
platform web component in the contract of each page that may use it, or in
`general` if every page may. Last, add its row to the table under
[The ones there are](#the-ones-there-are): `t/page-format/examples.t` compares that
with the code.

| Method | Returns |
|---|---|
| `name` | Its name in a page. The HTML is in an element of that name |
| `describe` | A sentence that the editor shows beside the text box. An admin reads it, so say what people see, not how it works |
| `roles` | `'everyone'`, or an arrayref of `parent`, `student`, `staff` and `admin`. These are roles in this tenant: someone who is signed in and has no role here has none of them. There is no default: a class without it is refused |
| `options` | Its options, [as a contract holds them](#the-contract). Each needs `describe`, a sentence for an admin on what it does. One of type `record` also needs `of`, which is `location` or `program-type`. The default is none |
| `data( $db, \%options, \%request )` | A hash of what its template reads |
| `example( $db, \%options, \%request )` | The same, invented: it is asked in place of `data` when a page is shown as an example. A class whose `roles` are not `'everyone'` is refused without it, and one for everyone is refused with it, because its `data` is always shown |
| `is_private` | True when all that it shows is a detail of a child, a family or a payer. The default is 0. The Claude connector then gets an empty element in its place, and `data` is not asked for |
| `script` | The path of a script, such as `/js/components/staff-note.js`, or undef for none. The page loads it once. The file must be under `public/` |

The handler asks for `roles` every time. Someone with none of them sees nothing in
its place, and `data` is not called. So if a person without a role in the tenant must see
the component, such as whoever pays for a child, use `'everyone'` and let the controller
or the step decide who gets the page.

**No detail of a child, a family or a payer may reach the Claude connector.** A component that shows nothing else says
`method is_private { return 1 }`. One that shows such details among other things holds them in the helper
`private_details` in its template, as [an .ep page does](workflows.md#what-the-claude-connector-may-not-read-on-a-page).
A value or a list of a page's contract is never private: they reach the connector as they are. So show a detail of a
person with a component, and never with a value.

An example shows nothing of a real person, and its words say that it is a sample. A
part that a script would load never arrives in an example, so the template shows
invented content in its place, as that of `family-home` does.

A component for everyone is asked for its `data` in an example too. Its `step_data` is
then what the contract's `example` gives, or `{}` when the contract has none. On such a
page no component gets a run, errors or answers, whatever the request holds.

**So a component for everyone must show some text with an empty `step_data`,** such as
"There is nothing to show here." `t/unit/theme-examples.t` shows each component alone, on a
page without an example, and fails when `data` returns undef or the template writes nothing.

A component for some roles gets the same `step_data` in `example`. If the contract's
`example` has what it needs, read it there and invent it only once.

`\%options` holds the text of each option that the page gives, with the values put
in. An option that the page leaves out is not there.

`\%request` holds:

| Key | Holds |
|---|---|
| `tenant` | The tenant's slug |
| `person` | The hash of the person who is signed in, or undef |
| `roles` | An arrayref of that person's roles |
| `run` | The workflow run, or undef |
| `step_data` | What the step prepared. In an example, what the contract's `example` gives, or `{}` |
| `action` | The address that takes the answers of one visitor's run: a form that posts goes here |
| `path` | The path of the page's own address, without its query: a form that filters the page asks for this one |
| `query` | The query of the page's address, as a hash of text. Of a name that was sent twice it has the last |
| `number` | Which block of this name it is on the page: 1 for the first |
| `count` | How many blocks of this name the page has |
| `heading_level` | The level for its heading, one below the heading before it |
| `has_title` | Whether the page shows a main heading: a `#` heading of its own, or the one its layout prints. A page has one `h1`, so a component may only write one when this is false |
| `errors` | `{ $field => $text }` for a refused form. Empty when nothing was refused |
| `typed` | `{ $field => $answer }` for a refused form. Undef when nothing was refused |

**When there is nothing to show,** `data` returns undef. The page then has no
element and no script for this block, and the log has a warning, not an error. Do
this when the record that an option names is gone: the rest of the page is still
shown. Do not do it only because `step_data` is empty, if the component is for everyone.

The template gets what `data` returned, and `heading`, `heading_level`, `number`
and `options`. Those four always come from the page. The template prints the
heading itself. A title or a layout that it sets does not reach the page.

**A platform web component with a form of its own** follows these rules:

- Its form posts to `action`, and the step of the page reads the answers.
- `action` is one address. If the page has two buttons that post to two addresses, such as
  accept and decline, the template writes a form for each and gives it its address itself,
  made from what `data` returned. A `form` block cannot do this: it has one button, and it
  posts to `action`.
- When the step refuses them, `data` gets the errors in `errors` and the answers
  in `typed`. Show each error beside its field, and fill in what was typed. The
  page itself lists all errors.
- `errors` and `typed` go to every platform web component on the page, unless a
  note says that a form block was sent. So give the fields names that nothing else
  on the page uses.
- Its form has no note, so nothing is filled in for a field that it leaves out.
- The hook adds the CSRF field.

**A larger example is `program-list`.** Its class is
`lib/Registry/Theme/V1/ProgramList.pm`, and its HTML
`themes/1/components/program-list.html.ep`. Look there for:

- **Options that are records.** Both have the type `record` and an `of`. The option
  holds the record's slug, `data` finds the record in the tenant's schema, and
  returns undef when it is gone.
- **Several blocks on one page.** From the second block on, `number` is at the end of
  every `id`, as in `filter-location-2`, and of every filter's name, as in
  `location_2`. `count` tells which of the names in the address belong to a block
  that is there.
- **A form that filters.** It is a GET form to `path`, with a button in
  `<noscript>`, so it works without JavaScript. It also sends on what was chosen in
  the other blocks.
- **The same with HTMX.** `hx-history="false"` makes Back ask for the page again.
  The copy that HTMX keeps has lost what was chosen in the lists.
- **What Firefox remembers.** When it loads a page again, it puts what was last
  chosen back into its forms. `autocomplete="off"` on the filters' form stops that, so
  the lists show what the page says.

**Read the database once for several blocks.** A step can put an object that has
read it into what `prepare_template_data` returns. Each block finds it in
`step_data`. `Registry::DAO::WorkflowSteps::ProgramListing` does so with `catalog`.
`data` must also work without it, as `program-list` does, because another page may
not have that step.

**Styles.** The page has an element with the component's name, and a browser shows an
element it does not know inline, as it does a word. If yours holds sections or
blocks, add its name to the rule in `public/css/app.css` below the comment that starts
with "Platform web components that hold sections".

**A new script must be served before the page that needs it,** because the static site
is deployed on its own. Ship the script in an earlier release. New styles can be
late in the same way, so make sure that the page can be used without them.

### How to convert a page

A new page is written in Markdown. `t/unit/page-list.t` refuses a new `.ep` file.
To convert an old one:

1. **Decide whether it can be converted now.**
   - Convert only pages of a workflow for now, whose names are `<workflow>/<step>`. The
     editor finds a page by its workflow (`pages_of` in
     `Registry::DAO::WorkflowSteps::PageEditor`), so one that a controller shows outside a
     workflow, such as `waitlist/offer`, is not in its list. Nobody could edit or preview
     it, and `t/security/preview-shows-nobody.t` fails. Before such a page is converted,
     `pages_of` needs another way to learn its address and who may open it.
   - Back or a reload can send [a refused form](#a-refused-form) again. A step
     that charges or books needs its own decision first.
   - A page called `index` cannot be converted yet.
   - `t/security/page-authority-declared.t` wants an `.ep` file for each name in
     `%Registry::Guard::PAGE_AUTHORITY`. Change that test's rule first for such a
     page.
   - Workflow steps get no uploaded file, only the text answers. A page with a
     `file-input` needs that work first.
   - List what the format cannot write, such as a table, or an attribute like
     `autocomplete`. Each such part becomes a platform web component, or goes.
     Move it whole, with its HTML as it is. It can be split later.
2. **Take pictures of the old page,** narrow and wide, light and dark, and with an
   error. Take them as each kind of person who sees something else there, and with
   nothing to list.
3. **Find who uses it.** Search the code and the tests for its name. Look for an
   `include` of the page, a link to an `id` on it, and scripts and tests that look
   for its markup. Some tests use a page only as an example of an `.ep` page: give
   them another one. An id in a converted form is the form's id, a dot and the
   field's id: `location.name`.
4. **Prepare the step.**
   - `prepare_template_data` returns the present answer of every field in the
     contract, also of those the page leaves out.
   - Where the step refuses, it returns `field_errors` beside `errors`.
   - Compare the names of its fields with [those a field cannot
     have](#names-that-a-field-cannot-have). A name with brackets needs a platform
     web component or a new name.
5. **Prepare the controller,** if it is not `Registry::Controller::Workflows`, whose
   pages get what `Registry::WorkflowScreen` gives and whose forms go through
   `Registry::WorkflowRunner`. Another one passes `action`, and `step_data` if the
   contract needs it. Only the runner keeps what was typed in a refused form, so
   another controller needs that written.
6. **Write the page** in `themes/1/pages/<workflow>/<step>.md`, and
   [the platform web components](#writing-a-platform-web-component) that it needs.
   Add each to the table under [The ones there are](#the-ones-there-are). In their HTML:
   - An inline style becomes a class in `public/css/app.css`.
   - A link or a form that led to the page by a fixed address uses `path`. The same
     page can have several addresses: the storefront is at `/` too.

   A link in the Markdown cannot call `url_for`. Write the path itself: where the old
   page had `url_for('workflow_start', …)`, that is `/<workflow>`.
7. **Write its contract** in `lib/Registry/Theme/V1.pm`. A page without a
   contract, or a contract without a page, stops the application from starting. If
   the old page had an element with the class `landing-page` around it, leave that
   out and set `frame => 'full'`, which writes it. `title` is the old page's `% title`.
   It is plain text and cannot hold a value. If the old title does, as in "A place is open
   for Ann", put it into the page as a `#` heading, `# A place is open for {{waitlist.child}}`.
   The browser's title is then taken from the heading, with the value in it. Give the
   contract that value, and a `title` without one: "A place is open".
   A page with no form, no list and no values needs only `title`, `layout` and
   `describe => { page => '…' }`.

   Write `describe` too: the name that people have for the page, and a sentence for
   each value, list and field. An admin who writes no code reads them, so say what a
   thing is and not what type it has:

   ```perl
   describe => {
       page   => 'Adding or changing a location',
       values => { 'location.heading' => 'The heading: "New Location" or "Edit Location".' },
       lists  => { time_zones => 'The time zones to choose from.' },
       fields => { location => { capacity => 'How many people there is room for, as a whole number.' } },
   },
   ```

   This is shortened: a sentence that is missing stops the application from starting.
   `t/unit/theme-help.t` finds an example that the editor would show and that cannot be
   used. It also lists the names that people have for the pages: add yours there.

   If the contract has `data`, write `example` too, after `describe`: what the step
   would prepare, for nobody real. Two tests cover the page from then on:
   - `t/unit/theme-examples.t` shows every page and every platform web component with its
     example.
   - `t/security/preview-shows-nobody.t` previews every page as each role and looks for
     the people it has planted. When your page shows something new of a person, plant
     that there for a real family.
8. **Delete the `.ep` file.**
9. **Change the lists and the themes of tests.**
   - In `t/unit/page-list.t`, take the name out of `@NOT_YET` and lower `$MOST_LEFT`
     by one. In `t/unit/no-utility-classes.t`, take the file out of `@MOVED`.
   - `t/controller/page-editor-list.t` compares the editor's list with the pages there
     are: add yours.
   - Some tests run the application with a theme of their own: the one in
     `t/fixtures/themes`, or one that `Test::Registry::MadeTheme` makes. That theme
     does not have your page, and the `.ep` file is gone, so a journey that reaches
     the page fails, as one in `t/controller/pages.t` may. Add the page and a
     contract to that theme. `t/unit/theme.t` lists the pages of `t/fixtures/themes`.
10. **Test it.** Through the application, try: a new record and an old one, a
    refused form, a field that the page leaves out, a field that is cleared, a
    form with no note, and people who may not see the page. Look at its
    [preview](#how-a-preview-is-made) as each role that can open it. Then run `t/unit`,
    `t/security` and the tests from step 3.
11. **Compare it with the pictures,** and list every change that a person can see
    in the pull request. Compare the preview of each role with them too: only the
    people may differ, and what a script would do. From now on the page is in the
    editor's list. Open it there and read what it says the page may use, as an admin
    would.

### How blocks are read

A fenced block is read by the first word after its opening marks:

| First word | Read as |
|---|---|
| None | Text, shown as typed |
| `form` | A form |
| `markdown-ui-widget` | A form as Markdown UI writes it. See below |
| Anything else, `perl` or `json` too | A platform web component |

As in all Markdown, the marks may be three or more backticks or tildes, and a
block ends with at least as many of the same. A block indented by four spaces has
no name, so it is always text.

A block inside another means that the first was not closed, so it is an error with
the code `unclosed`. Only a block with no name can show another block, as this
document does: give the outer one more marks, or the other kind of mark. In a
block of tildes, a row of tildes with a word after it, such as `~~~~ Spring ~~~~`,
counts as the start of another block. Use backticks around such text.

In a form, a single word after `=` may go without quotes, as in `label=Name`. We
tell authors to quote all text, because that is always right.

### Forms in JSON

Markdown UI's own block name, `markdown-ui-widget`, is accepted, so that a form
copied from its tools can be used. It holds a form in JSON, which a `form` block
does not take:

````markdown
``` markdown-ui-widget
{
  "type": "form",
  "id": "location",
  "submitLabel": "Save",
  "fields": [
    { "type": "text-input", "id": "name", "label": "Name", "required": true },
    { "type": "select", "id": "time_zone", "label": "Time zone", "choices": "@time_zones" },
    { "type": "number-input", "id": "capacity", "label": "Capacity", "min": 1 }
  ]
}
```
````

Or in the short form, with the form's own line inside the block:

````markdown
``` markdown-ui-widget
form location "Save"
text-input name "Name" required=yes
```
````

Both give the same tree as a `form` block, and the same rules hold. In JSON:

- The keys of a field are the parts it takes, with `type` for its kind.
- Yes and no are `true` and `false`.
- Each choice is text, or `{ "value": "mon", "label": "Monday" }`.
- `submitLabel` is the text of the button. Only here can it hold quotation marks.
- Text cannot hold a line break (`\n` or `\r`), because the field in the browser
  has one line and would send it back changed. `help` and the default of a
  `textarea` can.
- A number keeps the digits it was written with, except that `1e3` is written out
  as `1000`. It has 15 digits at most.
- A mistake in a field is given the line where the block starts, and its message
  names the field. If the JSON itself cannot be read, the error has the line where
  reading stopped.

### How this differs from Markdown UI

The form syntax comes from [Markdown UI 0.4](https://markdown-ui.com/spec/). We
take its `form`, `text-input`, `button-group`, `select`, `select-multi` and
`slider`. The differences:

| Markdown UI | Here |
|---|---|
| Has charts, quizzes and questions | Refuses them, with the code `unsupported` |
| A field may stand alone | A field must be in a form, because nothing else would send its answer |
| An id may be left out | A field must have an id, because it names the answer |
| Its short form has no place for a label on some kinds | Every field must have a label |
| One word of text may go without quotes | A label, placeholder, text default or button in its place must have them |
| Skips a field it cannot read | Reports it as an error |
| Draws the form with a script | The server writes ordinary HTML fields, so a form works without JavaScript |

`key=value`, `value="label"` choices, `@lists` and the other kinds of field are
our additions.

### For whoever writes contracts and pages next

- **A component that has fields brings its own form and button.** A component
  cannot sit inside a form block. Leave the form and fields it supplies out
  of the contract's `forms`: `check` does not see them, so it would report a
  required one as missing.
- **A field's id cannot hold brackets.** A step that reads names such as
  `location_configs[1][capacity]` needs a component that writes those fields, or
  must change to flat names.
- **A default that does not fit its `step` is not an error.** A browser may
  refuse to send it.
- **The text of a button cannot hold quotation marks.** Markdown takes the
  backslashes out of a block's opening line before we see it, so `\"` arrives as
  `"`. JSON has no such limit.
- **The step still checks every answer.** `required`, `min` and the other rules
  in a page help the person who fills it in. They protect nothing.

### Tests

`t/page-format` holds the tests of the format. `t/page-format/examples.t` reads
every example in this document and checks it.

| Test | Of |
|---|---|
| `t/unit/theme.t` | Themes and contracts, and every shipped page against its contract |
| `t/unit/page-html.t` | The HTML of a page |
| `t/unit/form-note.t` | The note |
| `t/controller/pages.t` | Pages, refused forms and platform web components in the real application, with the theme in `t/fixtures/themes` |
| `t/unit/page-list.t` | Which pages are converted, and which are not |
| `t/controller/platform-components.t` | `family-home` and `program-list` in the real application |
| `t/unit/theme-examples.t` | That no page or platform web component lacks its example, that each can be shown, and that no request can ask for one |
| `t/unit/theme-help.t` | What the editor says a page may use, and that every example can be used |
| `t/unit/page-reader.t` | Reading a text in a process of its own: the limits and the line |
| `t/unit/editing-guide.t` | [The guide for admins](../guides/editing-pages.md): its examples, its words and its limits |
| `t/dao/theme-page.t`, `t/dao/theme-settings.t` | Saving a tenant's own page, and its settings |
| `t/dao/theme-page-records.t` | The locations and program types that a page names, and what is said of one that is not there |
| `t/database/theme-pages.t` | The two tables in every tenant's schema |
| `t/controller/own-pages.t` | Which page a tenant is shown |
| `t/controller/kept-pages.t` | How many pages a process keeps once they are read |
| `t/controller/page-editor-entry.t` | Who may open the editor, and that no link changes anything |
| `t/controller/page-editor-list.t` | The list of pages, the state of each, and what the admin's home says |
| `t/controller/page-editor.t` | Editing and saving |
| `t/controller/page-editor-history.t` | The history, and every way back |
| `t/controller/page-editor-ended.t` | The text comes back when the sign-in has ended, and any other button says that nothing was changed |
| `t/controller/page-preview.t`, `t/playwright/page-preview.spec.js` | The preview: what each kind of person would see, who may ask, and what the frame may do |
| `t/security/preview-shows-nobody.t` | That no preview shows a real person or anything of another tenant |
| `t/controller/page-editor-of-tenants.t` | How a tenant comes to the editor and loses it, and that only its own admin uses it |
| `t/playwright/page-editor-journey.spec.js` | The guide's tasks in a browser, with its own examples |
| `t/playwright/page-preview-journey.spec.js` | A preview, a mistake, a save and the way back in a browser |
| `t/playwright/page-editor.spec.js`, `t/playwright/page-editor-save.spec.js`, `t/playwright/page-editor-history.spec.js` | The menu's entry, saving and going back in a browser |
| `t/playwright/storefront.spec.js` | The storefront in a browser, for a visitor and a parent, with and without JavaScript |
| `t/playwright/page-styles.spec.js` | How a page's words look on a phone and in a wide window |
| `t/playwright/back-to-a-filtered-page.spec.js` | Going Back to a filtered page shows the whole page |
| `t/controller/own-storefront.t`, `t/playwright/own-storefront.spec.js` | A tenant's own storefront with two program lists |
| `t/controller/theme-moves.t` | A tenant's own pages, moved to another install |
| `t/security/theme-page-is-text.t` | That a stored page is only ever text, and that only the editor saves one |
| `t/security/page-editor-shows-text.t` | That the editor shows what was typed as text |

To add an example, put it in a fenced block marked `markdown`. A block of Perl
is marked `perl` and is not tested. Any other mark makes the test fail.

An example must have no mistakes under the contract in that test.
`example-list` is invented there. `program-list` takes its options from the theme,
so no example can use one that it does not have.
To show a mistake, put `<!-- error: CODE -->` on the line above the block, and quote the message above
that. The test fails if the page gives any other code or message.
