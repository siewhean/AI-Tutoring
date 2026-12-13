# Notebook screen: design plan

Status: plan for week one (tickets N01, N04, N06). Checked against Apple's Human Interface
Guidelines pages fetched on 7 December 2026 from the apple-design-skill mirror. Nothing here has
been seen on a device yet; G0 and G1 are where it gets tested.

## Context

Platform: iPadOS first (iPad Air 5 with Apple Pencil), built in Flutter. Audience: learners aged
about 11 to 15, and adult reviewers in the alpha. Screen: the notebook page, where the student
writes and the AI tutor marks, asks and demonstrates.

**Thesis.** The page is the classroom and the tutor is a second pen. Everything that is not the
page or the pen stays quiet.

**What it should be remembered by.** The tutor's indigo pen: one ink colour that only the tutor
ever uses, on the page, on its cursor and on the one button that calls it.

## Colour tokens

One colour means one thing. Indigo means "the tutor"; nothing else in the app uses it.
Contrast figures were computed from the hex values (WCAG relative luminance).

| Token | Light | Dark appearance | Role | Contrast |
| --- | --- | --- | --- | --- |
| `paper` | #FFFFFF | #ECECE8 | Page surface | |
| `studentInk` | #1C1C1E | #1C1C1E | The student's pen | 17.01:1 on #FFFFFF; 14.37:1 on #ECECE8 |
| `tutorInk` | #3634A3 | #3634A3 | Tutor marks and examples on the page | 9.65:1 on #FFFFFF; 8.14:1 on #ECECE8 |
| `tutorAccent` | #3634A3 | #A5A3FF | Mark button fill, tutor cursor in chrome | white label 9.65:1; black label on #A5A3FF 9.28:1; #A5A3FF on #1C1C1E 7.52:1 |
| `rule` | #D1D1D6 | #C7C7CC | Ruled lines and margin line, decorative only | 1.52:1, on purpose: it must not compete with ink |
| chrome | Cupertino dynamic colours (`systemBackground`, `label`, `secondaryLabel`) | same, resolved for dark | Toolbar and caption strip | `secondaryLabel` measured at 5.23:1 light, 7.69:1 dark |

The page stays paper coloured in the dark appearance and is only softened, never inverted:
`apple-pencil-and-scribble.md › Custom drawing` says that when people draw on top of existing
content "you want to prevent the dynamic adjustment of colors so that the markup remains sharp
and visible", and `dark-mode.md › Dark Mode colors` says "Soften the color of white
backgrounds". Ink colours therefore stay the same in both appearances.

Student ink and tutor ink differ by only 1.76:1 in luminance, so colour is never the only cue
(`accessibility.md`: "Convey information with more than color alone ... Offer visual
indicators, like distinct shapes or icons"). The tutor's ink is also told apart by **where** and
**how** it appears:

| Tutor output | Non colour cue |
| --- | --- |
| "Look here" | A loose hand drawn ellipse around the line, never over the strokes |
| "Check this step" | A wavy underline under the line |
| Correct step | A tick at the line's trailing end, with the caption "This step is right" |
| Worked example | Only inside a framed box labelled "Tutor's example", or on a new page |
| Every tutor action | A caption in the strip, read by VoiceOver |

No red and green marking anywhere. A wrong step is never shown as red.

## Type

System font throughout (SF Pro through Flutter's Cupertino theme), scaled with the person's
text size setting. Captions use the Body style, 17 pt at the default size; the minimum anywhere
is 11 pt (`typography.md`, iOS and iPadOS table). The tutor's handwriting is the brand
expression; a second display typeface would compete with it, so there is none. Typeset fallback
for an unsupported symbol uses the same system font with tabular figures.

Captions must still work at 200 percent text size (`accessibility.md › Support larger text
sizes`): the strip grows downward and wraps; it never truncates the tutor's question.

## Layout

```
Regular width (iPad portrait or landscape, full screen)
+--------------------------------------------------------------------------+
| < Notebooks  Linear equations  Undo Redo  Pen Highlighter Eraser Lasso  |   (empty)   |  Hint  Ask  Conversation  [ Mark ] ... |
+--------------------------------------------------------------------------+
|  (o) AI tutor   What made you choose addition here?        [Type reply] [Stop] |   <- caption strip, only while the tutor is active
+--------------------------------------------------------------------------+
|   |  3x + 7 = 22                                                         |
|   |  3x = 22 + 7     ( ~~~~~~~ )  <- tutor ellipse, indigo               |
|   |                                                                      |
|   |  +--------------------------+                                        |
|   |  | Tutor's example          |                                        |
|   |  | 2y + 4 = 12              |                                        |
|   |  +--------------------------+                                        |
|   |   (margin line)                                                       |
|   ------------------------------ page gap ------------------------------  |
|   |  page 2 ...  (pages scroll as one continuous notebook)    [ + Add page ] |
+--------------------------------------------------------------------------+
  Conversation opens a side pane with the tutor's turns; the page stays writable beside it.

Compact width (Split View or Slide Over)
+------------------------------------+
| <  Page 3        Undo Redo  [Mark] |
| Pen Hl Eraser Lasso    Hint Ask ...|   <- second toolbar row; nothing is removed
+------------------------------------+

The middle 160 points of every toolbar row stay empty. iPadOS keeps the top centre for its
multitasking control and cancels every second quick tap there (measured on iPad Air 5, 9 Dec).
A tool's options popover hangs just under its own button. The touch that closes it (a tap
anywhere outside) does nothing else: it never draws, erases or selects.
| (o) AI tutor  What made you ...    |
| [Type reply] [Stop]                |
+------------------------------------+
|  page, scaled to width             |
```

Decisions and their sources:

| Decision | Source |
| --- | --- |
| Toolbar at the top edge, caption strip directly under it. Both hands write below and beside the line, so the top is the one edge neither hand covers. | `apple-pencil-and-scribble.md`: "Avoid placing controls in locations that may be obscured by either hand." |
| Leading: back and title. Centre: pen, eraser, lasso (whose menu sets the question), undo, redo. Trailing: Hint, Ask, then Mark. | `toolbars.md`, the leading, centre and trailing placement rules. |
| Mark is the only prominent, tinted button and sits at the trailing end. Hint and Ask are plain. | `toolbars.md`: "Use the .prominent style for key actions ... Only specify one primary action, and put it on the trailing side of the toolbar." |
| Toolbar symbols stay monochrome; indigo appears in the toolbar only on Mark. | `toolbars.md`: "Avoid applying a similar color to toolbar item labels and content layer backgrounds." |
| Pencil marks the page the moment it touches; there is no "draw mode". A finger scrolls and zooms; a setting lets a finger draw. | `apple-pencil-and-scribble.md`: "Let people make a mark the moment Apple Pencil touches the screen", and "Let people choose when to switch between Apple Pencil and finger input." |
| Every toolbar control responds to the Pencil as well as a finger. | Same page: a control that ignores Apple Pencil "might seem to be unresponsive". |
| Undo and Redo get toolbar buttons with the standard symbols. A two-finger tap undoes and a three-finger tap redoes, as in other iPad notebooks; the brief note names the action ("Undo Erase", "Redo Move"). | `undo-and-redo.md`: "use the standard system-provided symbols and put the buttons in a toolbar", "Avoid redefining standard gestures", "Briefly and precisely describe the operation". |
| Compact width keeps every function and moves tools to a second toolbar row. | `layout.md`: "Keep functionality the same as size classes change", and "Determine layout based on size classes, not device type or orientation." |
| All targets at least 44 by 44 pt. | `accessibility.md`, iOS and iPadOS: 44x44 pt default, 28x28 pt minimum. |

### Notebook library and pages (merged from PR 27, 13 Dec)

- The app opens on a notebook library: covers with a title and colour. Back from a notebook
  returns there. Loose pages from older builds move into a "Recovered pages" notebook on
  launch, never over an existing file.
- Inside a notebook, every page sits in one vertical scroll (pan with momentum, pinch to zoom,
  a zoom badge while zoomed). Each page keeps its own ink file; the Pencil writes on whichever
  page it touches, and that page's tools and undo apply.

### Writing tools

| Tool | Behaviour |
| --- | --- |
| Pen | Three quick sizes, each fine-tuned with a slider; six colours. Draw and hold snaps a line, arrow, triangle, rectangle, ellipse or circle, then keeps following the Pencil (a line's end, a box's corner, or size and turn) until it lifts. Lines snap only to level, upright and 45 degrees; a level line near a rule sits on it. |
| Highlighter | Even, see-through marks under the ink. Same-colour marks do not darken where they overlap. Hold to straighten. |
| Eraser | Partial or whole-stroke; an option erases highlighter only. |
| Lasso | Loop to select, or tap a stroke. Drag to move, corner handle to resize, top handle to turn. Actions: Set as Question, Duplicate, Delete, recolour (highlighter colours when only marks are selected). |

### Alignment guides

While a lasso selection moves or resizes, or a held shape follows the Pencil, its edges,
centre and line ends lock onto the edges, centres and straight-line ends of other ink, and the
page centre, within 4 screen points. A thin blue guide spans both items, a light tick plays, and
the guide goes when the Pencil lifts. Handwriting (under 40 page units each way) is never a
target, so guides do not flicker across a page of working.

## The tutor as an AI feature

| Rule | How the screen follows it |
| --- | --- |
| `generative-ai.md`: "Communicate where your app uses AI ... Never trick someone into thinking they're interacting with ... a human" | The caption strip always starts with an "AI tutor" label and the tutor's pen symbol. The tutor never signs with a human name. |
| `generative-ai.md`: "Make it easy for people to refine or revert generated results" | Each tutor mark has two actions in its caption: "That's not what I wrote" (correct the reading) and "Hide tutor ink". Tutor ink sits in its own layer, so hiding it never touches the student's strokes. |
| `generative-ai.md`: "Factor processing time into your design" and give "specific, reassuring feedback" | While a turn runs, the strip says what is happening: "Reading your line", then "Checking each step". The page stays writable the whole time, and writing cancels the turn as the protocol requires. |
| Agency | Stop is always one tap away while the tutor is active, in the strip and in place of Mark. |

## Motion

One orchestrated moment: the hand back. After an example, the tutor's nib travels from the
example box to the student's line, rests for a beat, and fades; then the strip says "Your turn".
Everything else is instant or the system default.

`motion.md` asks to "Make motion optional" and "Let people cancel motion". With Reduce Motion
on, the tutor's strokes appear as whole groups with their captions, the nib does not travel, and
Stop always cancels at once. The tutor's pen never jitters while waiting; it rests still.

## Critique of this plan

Would this plan fit any note taking app? The white page, system type and top toolbar would.
What makes it this product is the single tutor colour carried from the Mark button to the pen,
the framed "Tutor's example" box that keeps the tutor out of the student's work, and the hand
back moment. That is enough identity; adding a brand typeface or a coloured page would spend
boldness in a second place. Checked against the three common generated looks: no cream and
terracotta, no near black with an acid accent, no hairline broadsheet.

One thing to remove: an earlier idea for a coloured margin line. School exercise books use red
there, and red would read as "wrong". The margin line is now the same quiet grey as the rules.

## Open questions for G0 and G1

1. Does the Flutter engine deliver Apple Pencil coalesced and predicted touches? The G0 probe
   logs pointer event intervals; compare with the PencilKit spike on the same strokes.
2. Is 44 pt toolbar spacing comfortable with the Pencil held, or do reviewers want the tool group
   closer to the page?
3. Does the caption strip at the top pull eyes too far from the line under discussion? If so,
   try placing the strip just above the reserved example region instead, still above both hands.
