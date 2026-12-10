# App design

Decisions for every screen of the iPhone app. The reference is the Figma design "Route A". It is a guide, not a spec: features the app doesn't have are left out. Tokens and components live in `MinimalSync/Theme.swift`.

## Type
- **Typeface:** Host Grotesk, bundled (`MinimalSync/Fonts/HostGrotesk.ttf`, SIL OFL, licence beside it). One variable font file.
- **Scale** (pt at the default text size; every size scales with Dynamic Type through `relativeTo:`):
  - 44 light: the app name on Welcome only.
  - 34 light (`.display`): two-line screen headings.
  - 24 light (`.title`): sheet titles.
  - 16 regular (`.body16`): rows, fields, notices, body text.
  - 16 medium (`.button`): buttons.
  - 15 medium (`.label`): small buttons inside a card and a notice's action.
  - 13 regular (`.footnote13`): notes under cards, section labels, check results.
- **Weight:** regular, except light for headings and medium for buttons (agreed break).
- **Case:** sentence case everywhere, section labels too.

## Colour
Light appearance only; Welcome is dark.

| Token | Value | Use | Contrast |
|---|---|---|---|
| `page` | `#F3F1ED` | screen background | — |
| `surface` | `#FFFFFF` | cards, notices | — |
| `ink` | `#161513` | primary text, primary button | 16.2:1 on page |
| `inkSecondary` | `#6B665F` | labels, notes | 5.0:1 on page, 5.7:1 on white |
| `inkMuted` | `#8F8A83` | first line of a heading only (large text) | 3.0:1 on page |
| `line` | `#E4DFD8` | row separators, notice border | — |
| `controlOff` | `#DCD7CF` | disabled button, a check step not run | — |
| `amber` | `#D9772B` | failures only: the notice dot and a failed check | — |

## Spacing and shape
- Spacing: 4, 8, 16, 24, 32, 48 pt. Page margins 16; text that sits outside a card (headings, notes) is inset 8 more, so it lines up with the text inside cards (cards pad 20).
- 24 pt between blocks; 8 pt between a section label or note and its card.
- Cards and notices: 24 pt corners. The address field inside a card: 16 pt (24 − the card's padding, rounded to the grid).
- Buttons: capsules. Primary 54 pt tall; small card buttons 44 pt.
- Touch targets: at least 44 pt.

## Components (`Theme.swift`)
- `Screen`: page background, one scrolling column, the bottom buttons pinned 8 pt above the home indicator.
- `Heading`: two lines, muted then ink, 38 pt line height.
- `Card` with `ValueRow`, `ActionRow`, `RowLine` separators. A `ValueRow` puts the value under the label when the text is too large for one line.
- `Notice`: a problem, in ink on white with an amber dot, at the top of the screen; an optional action ("Re-pair receiver").
- `CheckStepRow`: one pairing step. Passed: a filled ink check. Failed: an amber cross. Not run: an empty circle in `controlOff`, name in secondary.
- `TypeToggles`: native toggles tinted ink. Workouts are hidden until the app can read them.
- Buttons: `PrimaryButtonStyle` (one per screen; `light` on Welcome), `QuietButtonStyle` (text only, under the primary), `SoftButtonStyle` (Scan QR code). Paste is the system `PasteButton`, tinted ink: iOS greys out a paste button whose colours don't contrast.
- Icons: SF Symbols only, on buttons without a text label: back (system), `xmark` to close sheets, `slider.horizontal.3` for Settings. iOS 26 draws them as round glass buttons.
- Confirmations for Re-pair and Reset are the iOS confirmation dialogs; their red destructive button is the only red in the app.

## What stands out
Problems: a notice at the top of the screen, the only place amber appears besides a failed check. No red text, no banners.

## Screens
Welcome → How it works → Send this to your agent → Connect your receiver → Choose what you share → Apple Health sheet → Status, with a Settings sheet. A connect link opened while paired checks the new receiver in a sheet.
- **Welcome:** the design's warm glow (four blurred ellipses on near-black, fading to black behind the text, `WelcomeGlow`), the app name, one sentence, a white "Get started" button.
- **How it works:** three plain steps in one card (the agent builds a receiver, the phone connects, you choose what to share), then a line in ink: the data goes straight from the phone to the user's receiver, encrypted, and we never see it.
- **Send this to your agent:** the start of the prompt in a card; Copy prompt is primary (it reads "Copied" after a tap), "I have a connect link" quiet. No Share: sharing to an agent's app doesn't open the right chat. Copy hands over the exact text from `spec/setup-prompt.md`.
- **Connect:** address field, Paste, Scan QR code; the plain-http warning under the card in ink. While checking, then after: the heading ("Checking the receiver", "Receiver connected") and the host, or a notice when a step fails, then the steps. Back is hidden while checking.
- **Status:** "Last synced / just now" (or "Sending your data…" on the first sync), the receiver, counts per type ("Not sent yet" for none).
- **Settings:** data types, Re-pair receiver, Reset, each with a note; Done saves, the close button doesn't.

## Widths
iPhone only (`TARGETED_DEVICE_FAMILY` 1). Checked at 402 pt (iPhone 17) at the default and an accessibility text size.
