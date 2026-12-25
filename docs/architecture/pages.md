---
stability: 1
covers:
  - lib/Registry/PageFormat.pm
  - lib/Registry/PageFormat
---
# Pages in Markdown

This is the format in which a tenant's admin will write a page. It cannot run
code, so a page cannot use a script to harm Registry or the people who read it.

**Nothing uses the format yet.** Registry can read such a page and list its
mistakes, but there is no editor for it yet, so no admin can save such a page
today. The plan for the rest is in the
[design](../superpowers/specs/2026-12-23-markdown-pages-design.md).

- To write a page, read [Writing a page](#writing-a-page).
- To work on the code, read [For developers](#for-developers) as well.

The names in the examples, such as `program-list` and `tenant.name`, only show
how to write a name. Which names there will be is not settled.

## Writing a page

### A whole page

````markdown
# Spring classes at {{tenant.name}}

Wear clothes that can get **messy**! Every class includes:

- clay and glaze
- an apron to borrow
- a snack

![Children at the pottery wheel](pottery-wheel)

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
limit 5
note Say "hi" at the front desk!
```
````

A platform web component is a ready-made part of a page. Registry builds it. This
one would show a list of your programs. You choose where it goes and set its
options.

- **Its name** goes after the backticks. A name has no spaces: `program-list`.
- **Its heading** goes on a line that starts with `#` and a space. You can have
  one heading, or none.
- **Each option** goes on its own line: its name, a space, then its value. The
  value is the rest of the line.

Some options take only one kind of value: a number in digits, `yes` or `no`, one
word from a list, or a short name. A short name is how Registry refers to one of
your own things, such as a location. It has no spaces or capitals: `main-hall`,
not `Main Hall`.

An option needs no quotes. You can put quotes around the whole value, straight
ones as in a form. If you put one at the start, put one at the end. They are not
shown, so `location "main-hall"` means the same as
`location main-hall`. If you want people to see quotes around the whole value,
write `\"` inside the outer ones:

````markdown
``` program-list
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

```markdown
![Children at the pottery wheel](pottery-wheel)
```

A photo is written like a link with `!` before it. The square brackets hold a
description, for people who cannot see the photo. The round brackets hold the
photo's name.

The description can hold only words. They may be bold or in italics, and may be a
`{{value}}`, but it cannot hold a link or another photo. To make the photo itself
a link, put the whole photo between a link's square brackets.

You can use only your own photos, not one from another site. A photo's name
has small letters, digits and single hyphens.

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
| Mistakes listed at one time | 100 |

### How to fix a mistake

Registry lists every mistake with its line and a message. The message says what
to do.

Fix what is listed, then check the page again. Some mistakes only come to light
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

> Write a photo as !\[What it shows\]\(photo-name): it needs a description, and the name of one of your photos in small letters, digits and single hyphens.

<!-- error: image -->
```markdown
![](pottery-wheel)
```

This photo has no description. Say in the square brackets what it shows. You see
the same message for an address in place of a name, or for a name such as
`pottery-wheel.jpg`. Code: `image`.

**A link or a photo in the description of a photo**

> The description of a photo holds only words: take this link out of it, and put it before or after the photo.

<!-- error: image -->
```markdown
![Children at [our kiln](/kiln)](pottery-wheel)
```

People who cannot see the photo hear the description as plain words, so a link in
it would be lost. Write `![Children at our kiln](pottery-wheel)`, and put
`[our kiln](/kiln)` in the text beside it. Code: `image`.

**A photo you do not have**

> There is no photo called `potery-wheel`. Did you mean `pottery-wheel`?

<!-- error: unknown_photo -->
```markdown
![Children at the pottery wheel](potery-wheel)
```

Correct the spelling, or choose another photo. Code: `unknown_photo`.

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

**A block that is not closed before the next one**

> The block `form` that starts on line 1 is not closed above this line: end it with a line that holds only the marks it starts with, such as ```.

<!-- error: unclosed -->
````markdown
``` form contact "Send"
text-input name "Your name"

``` program-list
limit 5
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

> Only its name stands on the opening line of a platform web component: a name has no spaces, as in program-list, and a heading and each option go on lines of their own below it.

<!-- error: component -->
````markdown
``` program list
location main-hall
```
````

Write `program-list`. Code: `component`.

**A name the page does not know**

> This page cannot hold a platform web component called `programs-list`. Did you mean `program-list`?

<!-- error: unknown_component -->
````markdown
``` programs-list
location main-hall
```
````

Correct the name. Code: `unknown_component`.

**An option it does not have**

> The platform web component `program-list` does not have the option `limits`. Did you mean `limit`?

<!-- error: option -->
````markdown
``` program-list
limits 5
```
````

Correct the option's name, or take the line out. Code: `option`.

**A value that does not fit**

> The option `limit` must be a number of no more than 15 digits, such as 5 or -1.5.

<!-- error: option -->
````markdown
``` program-list
limit five
```
````

Write `limit 5`. Code: `option`.

**A platform web component that is missing**

> This page needs the platform web component `program-list`: add a block that starts with ` ``` program-list`.

<!-- error: missing_component -->
```markdown
# Spring classes

Wear old clothes!
```

The page does not work without it. Put it back. Code: `missing_component`.

#### When there is too much

| The message starts with | What to do | Code |
|---|---|---|
| `This page is too long to read` | Shorten it, or make two pages of it | `too_long` |
| `Too many quotes, lists, links, photos or pieces of emphasis` | Look for a long row of `>` signs, or a list whose lines move further and further to the right | `too_deep` |
| `There are too many photos and links in this paragraph` | Put a blank line between some of them | `too_deep` |
| `This page has 20 more mistakes than the 100 told here` | Fix those in the list, then check the page again. Your number may differ | `too_many` |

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
| `lost` | Only when something is missing from the tree, or may be: `form`, `component` or `field` |
| `form` | Only with a `lost` field: the id of its form, if that is known |
| `opened` | Only for a block that is not closed before the next one: the line where it starts. `line` is then where the next one starts |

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
those that `parse` left out, so its list never has two of these.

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
        'program-list' => {
            required => 1,
            options  => {
                location => { type => 'record', required => 1 },
                limit    => { type => 'number' },
                sort     => { type => 'one_of', choices => [ 'date', 'name' ] },
            },
        },
    },
};
```

**What is not listed is not allowed.** Every part can be left out, and an empty
contract allows only ordinary Markdown with no photos.

`required` means that the page must have the thing. On a field it does not mean
that people must answer. That is the author's `required=yes`.

The types of an option:

| Type | The value must be |
|---|---|
| `text` | Anything. This is the type when none is given, and the only one that may hold a `{{value}}` |
| `number` | No more than 15 digits, such as `5` or `-1.5` |
| `yes_no` | `yes` or `no` |
| `one_of` | One of the `choices`, which it must have |
| `record` | The short name of a record: small letters, digits, hyphens and underscores, starting with a letter or digit. Whether the record exists is not checked |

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
| Draws the form with a script | The server will write ordinary HTML fields, so a form will work without JavaScript |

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
- **The default of a named list is not checked.** The contract holds only the
  list's name, so `select zone @time_zones Mars label="Time zone"` passes.
  Whoever shows the page has the choices, and must decide what to do with a
  default that is not among them.
- **A default that does not fit its `step` is not an error.** A browser may
  refuse to send it.
- **The text of a button cannot hold quotation marks.** Markdown takes the
  backslashes out of a block's opening line before we see it, so `\"` arrives as
  `"`. JSON has no such limit.
- **Put a time limit on reading a page.** No page we found takes more than two
  seconds to read, but a search cannot prove that there is none. Read a page when
  it is saved, not each time it is shown.
- **The step still checks every answer.** `required`, `min` and the other rules
  in a page help the person who fills it in. They protect nothing.

### Tests

`t/page-format` holds the tests. `t/page-format/examples.t` reads every example
in this document and checks it.

To add an example, put it in a fenced block marked `markdown`. A block of Perl
is marked `perl` and is not tested. Any other mark makes the test fail.

An example must have no mistakes under the contract in that test.
To show a mistake, put `<!-- error: CODE -->` on the line above the block, and quote the message above
that. The test fails if the page gives any other code or message.
