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

<!-- impeccable:design-map -->
Name: wooloo.dev
Colors: primary: accent #8AADF4; tertiary: warn #EED49F; neutral: bg #11111B; primary: accent-hover #A6C0F7; primary: accent-ink #11111B; neutral: bg-raised #181824; neutral: bg-hover #202030 (+6 more in the sidecar)
Fonts: ui-rounded (display, display-post, headline, headline-post, title, title-lg); -apple-system (lede, lede-post, body, body-sm, body-card, nav, label, label-sm); ui-monospace (code)
Spacing: xs 8px, sm 12px, md 16px, lg 24px, xl 32px, section 88px
Radius: code 6px, control 8px, block 10px, button 12px, card 14px, pill 999px
North Star: "The Window, Shown Plainly"
Rules:
- The One Blue Rule. Window Blue marks what you can act on or where focus is: links, the primary button, focus rings, the spotlight.
- The Amber Means Caution Rule. Preview Amber appears only where the reader should be careful: the preview status and caution notes.
- The Rounded Heading Rule. SF Pro Rounded is for headings, the brand name and step numbers only; everything a reader reads at length is SF Pro Text.
- The Balanced Text Rule. Headings use `text-wrap: balance`, paragraphs and list items `text-wrap: pretty`.
- The Window Leads Rule. Only the product (its screenshots, video and icon) casts a shadow.
Elevation:
- Window lift: 0 30px 80px rgba(0, 0, 0, 0.55)
- Phone lift: 0 24px 60px rgba(0, 0, 0, 0.5)
- Icon lift: 0 10px 30px rgba(0, 0, 0, 0.45)
- Spotlight: 0 0 0 200vmax rgba(9, 9, 16, 0.62)
Don't:
- Don't add shadows to cards, buttons or other site UI; depth belongs to product imagery.
- Don't use Preview Amber for anything but preview status and cautions.
- Don't fill sections or headings with Window Blue.
- Don't use the app's exact theme tokens here by assumption; the site keeps its own sibling palette.
- Don't set long text in SF Pro Rounded or in monospace.
- Don't put a bar down one side of a box, or a kicker label above a heading.
Do:
- Do let the product screenshot or video carry the page; give it the Window lift and a Hairline border.
- Do use Window Blue for links, focus and the single primary action per view.
- Do underline links inside paragraphs and list items (45% blue underline, offset 0.18em).
- (+3 more)
Full: .impeccable/design-full.md (read a section when you need its detail)
