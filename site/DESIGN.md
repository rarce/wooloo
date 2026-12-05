---
name: wooloo.dev
description: The website of wooloo, a native macOS client for Herdr; home, Android companion page and blog.
colors:
  accent: "#8AADF4"
  accent-hover: "#A6C0F7"
  accent-ink: "#11111B"
  warn: "#EED49F"
  bg: "#11111B"
  bg-raised: "#181824"
  bg-hover: "#202030"
  line: "#2A2A3C"
  line-strong: "#3A3A52"
  line-hover: "#4A4A66"
  text: "#F4F4F8"
  text-2: "#C4C4D4"
  text-3: "#9A9AB2"
typography:
  display:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(32px, 5vw, 52px)"
    fontWeight: 700
    lineHeight: 1.06
    letterSpacing: "-0.025em"
  display-post:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(36px, 5.5vw, 60px)"
    fontWeight: 700
    lineHeight: 1.08
    letterSpacing: "-0.035em"
  headline:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(27px, 3.6vw, 36px)"
    fontWeight: 700
    lineHeight: 1.15
    letterSpacing: "-0.02em"
  headline-post:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(26px, 3.3vw, 34px)"
    fontWeight: 700
    lineHeight: 1.2
  title:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "19px"
    fontWeight: 700
    lineHeight: 1.3
    letterSpacing: "-0.01em"
  title-lg:
    fontFamily: "ui-rounded, SF Pro Rounded, -apple-system, BlinkMacSystemFont, Helvetica Neue, Arial, sans-serif"
    fontSize: "22px"
    fontWeight: 700
    lineHeight: 1.25
    letterSpacing: "-0.01em"
  lede:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(17px, 2.2vw, 20px)"
    fontWeight: 400
    lineHeight: 1.55
  lede-post:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "clamp(18px, 2.3vw, 22px)"
    fontWeight: 400
    lineHeight: 1.55
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.6
  body-sm:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "16px"
    fontWeight: 400
    lineHeight: 1.6
  body-card:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "15.5px"
    fontWeight: 400
    lineHeight: 1.6
  nav:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "15px"
    fontWeight: 400
    lineHeight: 1.6
  label:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.6
  label-sm:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, Helvetica Neue, Arial, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.5
  code:
    fontFamily: "ui-monospace, SF Mono, Menlo, monospace"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.5
rounded:
  code: "6px"
  control: "8px"
  block: "10px"
  button: "12px"
  card: "14px"
  pill: "999px"
spacing:
  xs: "8px"
  sm: "12px"
  md: "16px"
  lg: "24px"
  xl: "32px"
  section: "88px"
components:
  button-primary:
    backgroundColor: "{colors.accent}"
    textColor: "{colors.accent-ink}"
    rounded: "{rounded.button}"
    padding: "0 22px"
    height: "48px"
  button-primary-hover:
    backgroundColor: "{colors.accent-hover}"
  button-secondary:
    backgroundColor: "{colors.bg-raised}"
    textColor: "{colors.text}"
    rounded: "{rounded.button}"
    padding: "0 22px"
    height: "48px"
  button-secondary-hover:
    backgroundColor: "{colors.bg-hover}"
  nav-link:
    textColor: "{colors.text-2}"
    rounded: "{rounded.control}"
    padding: "6px 10px"
  nav-link-hover:
    backgroundColor: "{colors.bg-raised}"
    textColor: "{colors.text}"
  status-pill:
    textColor: "{colors.warn}"
    rounded: "{rounded.pill}"
    padding: "3px 10px"
  card:
    backgroundColor: "{colors.bg-raised}"
    rounded: "{rounded.card}"
    padding: "24px 26px 26px"
  code-block:
    backgroundColor: "{colors.bg-raised}"
    textColor: "{colors.text}"
    typography: "{typography.code}"
    rounded: "{rounded.block}"
    padding: "14px 16px"
---

# Design System: wooloo.dev

## Overview

**Creative North Star: "The Window, Shown Plainly"**

The site exists to show the real wooloo window. The screenshot and the demo video are the hero of every page that has them; everything the site draws itself (header, buttons, cards, steps) stays flat, dark and quiet so the product reads first. Copy is short and exact, in the same plain voice as the app: it says what the app does, what it connects to and what it does not include.

The palette is a sibling of the app's Catppuccin theme, not a copy of it: a deeper ground (#11111B), one periwinkle blue for links and the one primary action, and one amber reserved for preview and caution. Headings are set in SF Pro Rounded, which gives the page the soft Apple voice of the app's icon; body text is SF Pro Text at a comfortable 17px. Depth exists only under product imagery.

Density follows the reader: the home page is a single centered column that widens into grids for features and cards; the blog is an editorial column with a sticky table of contents on wide screens.

**Key Characteristics:**
- Product screenshots and video are the only imagery and the only lifted elements.
- One blue for links, focus and the primary action; one amber for "early preview" and cautions.
- SF Pro Rounded headings over SF Pro Text body, on a near-black ground.
- Hairline borders (#2A2A3C) and a raised fill (#181824) instead of shadows for site UI.
- Links in running text are underlined, so they are never told apart by color alone.

## Colors

A night-dark Catppuccin family with one cool accent and one warm caution, every text tone above 5.8:1 on every ground.

### Primary
- **Window Blue** (accent): links, the primary "Download for macOS" button, focus rings, the tour's spotlight and minimap highlight, mono labels in blog diagrams. **Hover Blue** (accent-hover) is its hover state; **Ink** (accent-ink) is text on a blue fill (8.4:1).

### Tertiary
- **Preview Amber** (warn): the "Early preview · Not notarized yet" pill (with a 45% amber border) and the 45% amber border of caution notes. Nothing else: neutral or good news never wears amber.

### Neutral
- **Night Ground** (bg): the page.
- **Raised Panel** (bg-raised): cards, code blocks, notes, the secondary button, nav hover, table headers.
- **Hover Panel** (bg-hover): hover fill of the secondary button and the Copy button.
- **Hairline** (line), **Strong Line** (line-strong), **Hover Line** (line-hover): card and figure borders, button and step-number borders, hovered borders.
- **Primary Text** (text, 17:1): headings, emphasized words, button labels.
- **Secondary Text** (text-2, 10.9:1): ledes, body copy in sections and posts, nav links.
- **Tertiary Text** (text-3, 6.8:1): meta lists, captions, footer, breadcrumbs, dimmed tour areas.

### Named Rules
**The One Blue Rule.** Window Blue marks what you can act on or where focus is: links, the primary button, focus rings, the spotlight. It never fills a section, a card or a heading.

**The Amber Means Caution Rule.** Preview Amber appears only where the reader should be careful: the preview status and caution notes.

## Typography

**Display Font:** SF Pro Rounded (ui-rounded, with -apple-system and Helvetica Neue fallbacks)
**Body Font:** SF Pro Text (-apple-system, with Helvetica Neue and Arial fallbacks)
**Label/Mono Font:** SF Mono (ui-monospace, Menlo)

**Character:** Rounded, tightly tracked bold headings feel friendly and Mac-native without decoration; the neutral text face keeps long explanations calm.

### Hierarchy
- **Display** (700, clamp(32px, 5vw, 52px), 1.06): the hero headline. Blog titles go larger (clamp(36px, 5.5vw, 60px), 1.08, -0.035em, max 17–20ch).
- **Headline** (700, clamp(27px, 3.6vw, 36px), 1.15): section headings; post sections at clamp(26px, 3.3vw, 34px).
- **Title** (700, 19px–22px, 1.25–1.3): card and feature-area headings.
- **Lede** (400, clamp(17px, 2.2vw, 20px), 1.55): the sentence under a headline, in Secondary Text, max 34–41em.
- **Body** (400, 17px, 1.6): running text; cards and lists drop to 15.5–16px. Prose columns stay under 760px.
- **Label** (400, 13–14px): meta lists, captions, footer, breadcrumbs.
- **Code** (14px, 1.5): commands, inline code (0.88em with a raised fill and hairline; in blog prose a lighter fill without the hairline), blog mono labels (600, 12–13px, uppercase, 0.05–0.09em).

### Named Rules
**The Rounded Heading Rule.** SF Pro Rounded is for headings, the brand name and step numbers only; everything a reader reads at length is SF Pro Text.

**The Balanced Text Rule.** Headings use `text-wrap: balance`, paragraphs and list items `text-wrap: pretty`.

## Layout

One centered container (max 1120px; 960px on the Android page, 720px on the privacy page) with 16px side padding, 32px from 720px up. Sections are separated by 88px of top padding and announced by a Headline. The home hero is only the headline, lede, actions and a one-line meta row over the full-width video, so the window starts in the first viewport (the header already carries the icon); features, cards and links turn into two columns at 720px and three at 1000px (16px gaps). The features tour becomes a two-column sticky layout from 960px, where the screenshot stays in view while the text areas scroll. Blog posts use a 230px sticky table of contents beside the prose from 1050px.

Narrow screens drop optional navigation (Features, Android, Privacy, the GitHub label) instead of wrapping, and buttons in the hero become full width under 480px.

## Elevation & Depth

Site UI is flat: cards, code blocks, notes and buttons sit on the ground with a raised fill and a hairline. Shadows appear only under product imagery, so the window reads as an object lifted off the page.

### Shadow Vocabulary
- **Window lift** (`box-shadow: 0 30px 80px rgba(0, 0, 0, 0.55)`): the hero screenshot or video and the sticky tour screenshot.
- **Phone lift** (`box-shadow: 0 24px 60px rgba(0, 0, 0, 0.5)`): Android screenshots.
- **Icon lift** (`box-shadow: 0 10px 30px rgba(0, 0, 0, 0.45)`): the app icon in the Android page hero.
- **Spotlight** (`box-shadow: 0 0 0 200vmax rgba(9, 9, 16, 0.62)` with a 2px Window Blue border): dims the tour screenshot around the area being described.

### Named Rules
**The Window Leads Rule.** Only the product (its screenshots, video and icon) casts a shadow. Anything the site draws itself stays flat.

## Shapes

Soft, consistent corners that grow with the size of the thing: 6px for inline code, 8px for nav links and small controls, 10px for code blocks and post figures, 12px for buttons and screenshots, 14px for cards and blog images, and full pills for status. Borders are 1px hairlines; step numbers are 30px circles. Boxes are closed all round: caution notes have a 10px radius and a faint amber hairline, the post TL;DR a 12px radius and a strong hairline. No box gets a bar down one side; meaning comes from a label (the TL;DR heading) or the border's color.

## Components

### Buttons
Calm and solid, 48px tall, made to be tapped.
- **Shape:** rounded (12px), 22px side padding, 16px semibold label, optional 18px leading icon.
- **Primary:** Window Blue fill with Ink text; one per view ("Download for macOS").
- **Secondary:** Raised Panel fill, Primary Text, Strong Line border ("View on GitHub", "Join the Android test").
- **Hover / Focus:** fills shift to Hover Blue or Hover Panel and borders to Hover Line over 0.15s; a 1px press on active; focus is a 2px Window Blue outline offset 3px. Reduced motion removes the transition.

### Chips
- **Status pill:** Preview Amber text, amber border at 45%, full pill, 13px. Used once per page for the preview status.

### Cards / Containers
- **Corner Style:** 14px.
- **Background:** Raised Panel with a Hairline border.
- **Shadow Strategy:** none (see The Window Leads Rule).
- **Internal Padding:** 24px 26px 26px; Title heading, 15.5px Secondary Text body.

### Navigation
- **Header:** brand (32px icon, 8px corners, lowercase "wooloo" in 19px Rounded bold) on the left; text links on the right in 15px Secondary Text, 8px corners, Raised Panel fill and Primary Text on hover. The current blog page is marked with the hover style and `aria-current`.
- **Mobile:** optional links are hidden by breakpoint rather than collapsed into a menu.
- **Skip link:** a Window Blue pill that appears at the top on focus.

### Code Block with Copy
Commands sit in a Raised Panel block (10px corners, 14px mono). A Copy button (32px, Hover Panel, Strong Line border, 13px) pins to the top right; the command wraps under it instead of scrolling on narrow screens.

### Numbered Steps
Real sequences ("Get started") are an ordered list with 30px circular numbers in Rounded semibold on Raised Panel with a Strong Line border, 46px text indent and 22px between steps. A step whose action leaves the page carries a button (Download in Get started, the three Google Play steps on the Android page) instead of an inline link; the home page ends on Get started.

### Feature Tour (signature)
Each feature area has a tiny wireframe minimap of the window (sidebar, terminal, files, Git) with its part in Window Blue. From 960px the screenshot is sticky beside the text, a blue-bordered spotlight glides between parts (0.45s, cubic-bezier(.3, .7, .2, 1)) and inactive areas dim to Tertiary Text. Reduced motion turns the movement off. Below 960px, where the sticky screenshot is hidden, each area shows its own crop of the window under its minimap.

### Blog Editorial
Breadcrumb, display title, lede, a meta line (author, date, topic in Tertiary Text), then a TL;DR box, cover figure and the prose column with a sticky table of contents (12px corners, hairline). Diagrams are Raised Panel blocks (14px) with mono labels; tables sit in a hairline frame and, below 600px, turn each row into a block whose cells are labeled with their column. Inline code in prose is a light fill with no border and does not break across lines.

## Do's and Don'ts

### Do:
- **Do** let the product screenshot or video carry the page; give it the Window lift and a Hairline border.
- **Do** use Window Blue for links, focus and the single primary action per view.
- **Do** underline links inside paragraphs and list items (45% blue underline, offset 0.18em).
- **Do** write the product name in lowercase, "wooloo", and keep the independence note ("not affiliated with or endorsed by Herdr, Anthropic or OpenAI") in the footer.
- **Do** keep every text tone at or above 4.5:1 on Night Ground, Raised Panel and Hover Panel.
- **Do** turn off transitions and smooth scrolling under `prefers-reduced-motion`.

### Don't:
- **Don't** add shadows to cards, buttons or other site UI; depth belongs to product imagery.
- **Don't** use Preview Amber for anything but preview status and cautions.
- **Don't** fill sections or headings with Window Blue.
- **Don't** use the app's exact theme tokens here by assumption; the site keeps its own sibling palette.
- **Don't** set long text in SF Pro Rounded or in monospace.
- **Don't** put a bar down one side of a box, or a kicker label above a heading. Takeaways in posts are an unboxed 19px line in Primary Text.
