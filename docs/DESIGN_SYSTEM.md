# forVEX Core design system

One look for every forVEX iPhone and iPad app (Build, Train, Scan, and every app after them).
The values and components live in one Swift package, **ForvexCore**, in this repo
(`Package.swift` at the root, sources in `ios/ForvexCore/`). Each app pins it to a version tag,
so a change here reaches an app only when that app moves its pin.

> **forvex-kit copy.** Copied from `nibblet/reecosystem-core` at tag 0.2.1 (commit 8e4c4a4) on
> 2026-11-29. The forvex-apps iOS apps pin this repo. The reecosystem-core copy stays for the old
> repos, and the two may diverge; nothing syncs them.

Adopted 2026-11-29 (Paul). Until then the Core files lived in forvex-train-ios and were copied
into Build and retyped in Scan; the copies drifted within a week, which is why this is a package.

Other standards build on this one and don't repeat it: [`SETTINGS_STANDARD.md`](./SETTINGS_STANDARD.md)
(the Settings layout) and [`ACCOUNT_DELETION.md`](./ACCOUNT_DELETION.md).

## Using it in an app

- Add the package: `https://github.com/nibblet/forvex-kit`, **Exact version** (for example
  `0.3.0`). In XcodeGen `project.yml`:

  ```yaml
  packages:
    ForvexCore:
      url: https://github.com/nibblet/forvex-kit
      exactVersion: 0.3.0
  ```

  then `dependencies: [{ package: ForvexCore }]` on the app target, and `import ForvexCore`.
- Apply `.coreThemed()` (follows light and dark) or `.environment(\.corePalette, .dark)` (a
  dark-only app) once at the root, plus `.dynamicTypeSize(...CoreType.maxDynamicType)`.
- **No local colours, sizes or radii.** Views read `@Environment(\.corePalette)`, `CoreSpace`,
  `CoreRadius` and `.coreFont(size, weight)`. A value an app needs that Core lacks is added here
  first, not in the app.
- **Before building a component, check this file.** If two apps need it, it belongs in Core.
  App-only flourishes (Train's coach face, Build's condition toggle, Scan's capture screens)
  stay in the app, built from Core tokens.

## Versions

Plain semver tags on this repo (`0.1.0`, `0.2.0`, ...). This repo has no other tags, and none
may be added that are not ForvexCore versions, or Swift Package Manager will pick them up.

- **Patch** (`0.1.1`): a fix that looks the same or closer to this spec.
- **Minor** (`0.2.0`): new tokens or components, or a visible change to an existing one.
- **Major**: a rename or removal that breaks an app's build.

Each tag gets a line in "Changelog" below. CI (`.github/workflows/forvexcore.yml`) builds the
package for the iOS Simulator with warnings as errors and runs its tests on every change.

## Tokens

### Colour

Dark is Train's look (Paul, 2026-11-29): a near-black canvas with see-through white cards, so
the blueprint grid shows faintly through them. Light uses solid surfaces and is used only by
apps that support light mode.

| Role (`palette.`) | Dark | Light | Use |
|---|---|---|---|
| `canvas` | `#080A0C` | `#F6F7F7` | Behind every screen |
| `surface` | white 4.5% (about `#131517`) | `#FFFFFF` | Cards, rows |
| `surface2` | white 8% (about `#1C1E1F`) | `#F9F9F9` | Inputs, nested panels, icon tiles |
| `ground` | white 6% | `#F5F5F5` | Segment tracks, wells |
| `border` | white 9% | `#E2E2E2` | Hairlines |
| `borderStrong` | white 12% | `#C9CACA` | Input edges |
| `text` | `#F1F5F9` | `#080A0C` | Body |
| `textSecondary` | `#94A3B8` (7.7:1) | `#606263` | Anything the owner needs to read |
| `textTertiary` | `#64748B` (4.2:1) | `#8A8B8C` | Placeholders, decoration, disabled only |
| `accent` | `#F97316` | `#F97316` | Brand, primary action, selection |
| `accentInk` | `#F97316` | `#A94E0F` | Accent text |
| `onAccent` | `#080A0C` | `#080A0C` | Text on the accent (7:1) |
| `positive` / `positiveInk` | `#2DD4BF` | `#2DD4BF` / `#1F9082` | Success, synced |
| `warning` / `warningInk` | `#F59E0B` | `#F59E0B` / `#A76B07` | Things to check |
| `danger` / `dangerInk` | `#F87171` | `#EF4444` / `#A32E2E` | Errors, destructive |

Fixed values: `CoreColor.markSlate` `#3A3D48` (the mark's slate diamonds), `CoreColor.blueprint`
`#FFF8F0` (the grid).

- **Orange is the brand and the call to action, never an error.** Errors use danger, things to
  check use warning, and each always travels with an icon (`CoreInlineMessage`).
- **Red is for destructive actions and errors only.** Sign out is primary text, not red.
- A see-through surface over something other than the canvas (a sheet, an overlay) draws the
  canvas under it first, so the panel stays solid (`CoreWorkingOverlay` shows how).

### Pipeline colours (0.3.0)

One hue per deal stage and one per exit strategy, the same in every app (Paul, 2026-12-02).
They label; they are not chart colours, and never carry meaning alone. `palette.ink(hue)` gives
the colour for text and marks, `palette.tint(hue)` the fill behind it. `CoreTag` draws a stage
(the word on a tinted capsule) and `CoreStripe` a strategy's bar at a row's edge.

| Stage (`CoreStageHue.of`) | Hue | Strategy (`CoreStrategyHue.of`) | Hue |
|---|---|---|---|
| Lead | slate | Retail flip (`retail_flip`, `flip`) | blue |
| Attempting, Contacted, Appointment, Underwritten | sky | Assignment (`assignment`, `wholesale`) | purple |
| Offer | teal | Wholetail | amber |
| Contract | amber | Rental | teal |
| Closed (Owned) | cyan | BRRRR | green |
| Rehab | indigo | Seller financing | pink |
| Listed | violet | Not picked | slate |
| Pending | pink | | |
| Sold, Assigned, Rented | green | | |
| Lost, Dead, Do not call, Historical | grey | | |

Each hue has a dark step (300 to 400) and a light step (700 to 800); both read at 4.5:1 or more
on their own tint over every surface (tested). No red: an ended deal is grey, because red is for
errors and destructive actions.

### Space, radius, touch

- `CoreSpace`: 4, 8, 12, 16, 20, 24, 32, 40, 48 (`s1` to `s12`).
- `CoreRadius`: field 8; button, row, nested, alert 12; card 16; large 20. Always
  `style: .continuous`.
- `CoreTap.minimum` 44 pt for every tap area, even when the glyph draws smaller;
  `CoreTap.row` 50 pt for settings rows.

### Type

SF Pro at the design's point sizes, scaled with Dynamic Type: `.coreFont(size, weight)` for text,
`.coreIcon(size, weight)` for SF Symbols. Never `.font(.system(size:))`. System text styles
(`.body`, `.footnote`) are fine too. Layouts hold up to `CoreType.maxDynamicType`
(`.accessibility2`). Sizes in use: 11 badge, 13 secondary and footers, 15 to 16 rows and
buttons, 17 emphasis, 19 empty-state title, 22 screen title.

`coreCaps()` (small monospaced capitals) is for data tags only, never section headers.

### Motion

`CoreMotion.press` (0.12 s ease-out) for presses, `CoreMotion.state` (a short spring) for
selection and expansion, a 0.97 press scale (`CorePressableStyle`). With Reduce Motion on, the
movement drops and only the fade stays.

### Surfaces and shadow

Cards are flat: Core surface, card radius, a 1 pt hairline, **no shadow** (Paul, 2026-11-29).
`corePanelShadow()` is for floating panels only (dialogs, overlays, hand-drawn popovers).

Screens sit on the canvas with the **blueprint grid** (`.coreScreen()`, or `.coreListCanvas()`
for a `List` or `Form`): neutral for browsing, `.active` (orange) for capture and live work,
`.review` (wider) for long reading. The grid draws in dark mode only.

## Components (ForvexCore 0.4.0)

| Role | Component | Notes |
|---|---|---|
| Card | `CoreCard`, `.coreSurface()`, `CoreNestedSurface` | Flat |
| Screen background | `.coreScreen()`, `.coreListCanvas()`, `CoreBlueprint` | |
| Theme | `.coreThemed()`, `corePalette` | |
| Button | `CoreButton` (primary, secondary, quiet, destructive), `CoreButtonStyle`, `CoreIconButton`, `CorePressableStyle` | Disabled keeps a readable label |
| Badge | `CoreBadge` | Dot plus word |
| Stage and strategy | `CoreTag`, `CoreStripe`, `CoreHue`, `CoreStageHue`, `CoreStrategyHue` | The word always shows; colour only helps find it |
| Inline message | `CoreInlineMessage` (error, warning, success, info; plain or banner) | Icon and words, announced to VoiceOver |
| Notice card | `CoreAlert` | Titled, coloured edge, optional action and close |
| Empty state | `CoreEmptyState` | What's missing, why, the action that fills it |
| Working | `CoreWorkingOverlay` | For a short blocking job |
| Brand | `CoreMark`, `CoreWordmark`, `CoreLockup`, `CoreScreenHeader` | Lockup over a 22 pt title |
| Settings parts | `CoreAccountHero`, `AccountInitials`, `CoreSectionHeader`, `CoreSectionFooter`, `CoreAppliesTo`, `CoreSettingsRow`, `CoreToggleRow`, `CoreRowDivider`, `CoreChoiceCard` | Layout in the Settings standard |
| Form fields | `CoreInput` (text or password), `CoreSelect`, `CoreSegmentControl`, `CoreChoice` | Label above, help or error below |
| List rows | `CoreListRow`, `CoreListGroup`, `CoreKeyValue`, `CoreCollapsibleSection`, `CoreDivider` | Outside a system `List`; the edge carries state, never meaning alone |
| Loading and error | `CoreSkeleton`, `CoreSkeletonRows`, `CoreLoadingState`, `CoreLoadPhase`, `CoreErrorState` | Skeleton only after 0.5 s; errors offer a retry |
| Dialog and confirmation | `CoreDialog`, `.coreConfirm(isPresented:_:action:)`, `CoreConfirmation` | Buttons stack at large text sizes |
| Custom tab bar | `CoreTabBar`, `CoreTabItem`, `CoreTabSymbol` | For apps that draw their own shell; others keep `TabView` |
| Data table | `CoreDataTable`, `CoreTableColumn`, `CoreTableRow`, `CoreTableValue` | Sortable, scrolls sideways |
| Home market (0.4.0) | `CoreAreaSetupView`, `CoreArea`, `CoreHomeMarket`, `CoreHomeMarketClient` | The shared "Where do you work?" setup step and its API client. iOS only (MapKit). [LOCATION.md](./LOCATION.md) |

Train's own copies of these (forvex-train-ios `Design/Core/`) move to the package in Train's
next pin change. Its tab icons stay Lucide through `CoreTabBar`'s `icon` builder.

## Patterns

Rules every app follows, whether or not a component exists for them yet.

- **Empty, loading and error.** Every list has an empty state. Loading over half a second shows
  a skeleton or a working overlay that says what is happening. Errors sit beside what they are
  about, say what happened and what to do, and offer `admin@forvex.app` when the owner can't fix it.
- **Destructive actions ask first** (`.coreConfirm`), saying what goes, what stays and that it
  can't be undone. The confirm button repeats the verb ("Delete scan"), never "OK" or "Yes".
  Cancel, close, tapping outside and Escape all leave things as they were.
- **Forms.** One column. The label sits above each field in caps, help sits below, and an error
  replaces the help with an icon and words saying how to fix it. Check a field when the owner
  leaves it or submits, not on every keystroke. The return key moves to the next field and the
  last one submits. The submit button shows its own spinner (`CoreButton(isLoading:)`) and
  nothing typed is lost when a submit fails. Use `CoreSelect` for up to about seven options,
  `CoreSegmentControl` for two to four short ones, and a pushed list for more.
- **Navigation.** Pushed screens use the system navigation bar, so back and swipe-back work as in
  any app. On iPad the tab bar becomes a sidebar (`.sidebarAdaptable`).
- **Copy.** Sentence case for rows, buttons and headers. Plain words; say what a thing does, not
  how it works. Footers end with who a setting applies to (`CoreAppliesTo`). One contact
  address, `admin@forvex.app`.
- **Accessibility floor.** 44 pt taps, a VoiceOver label on every icon-only control, decorative
  images hidden, text that scales to `.accessibility2`, Reduce Motion respected, and meaning
  never carried by colour alone.

## Changelog

| Version | Date | Change |
|---|---|---|
| 0.4.0 | 2026-12-04 | The home market: `CoreAreaSetupView` (Apple's address search on the phone, a ZIP field when a city has several, a typed ZIP on its own), `CoreArea`, `CoreHomeMarket` and `CoreHomeMarketClient` for `GET`/`PUT /api/workspace/location`. Every app asks once per workspace at setup ([LOCATION.md](./LOCATION.md)). |
| 0.3.0 | 2026-12-02 | Pipeline colours: a hue per stage and per exit strategy (`CoreHue`, `CoreStageHue`, `CoreStrategyHue`), `palette.ink(_:)` and `palette.tint(_:)`, `CoreTag` and `CoreStripe`. `CorePalette` gains `scheme` (an init parameter that defaults to dark, so existing palettes build unchanged). First used by Deal's list and deal screen. |
| 0.2.1 | 2026-11-29 | `CoreButtonStyle` (`CoreButton`'s look for `ShareLink`, `Menu` labels and custom buttons). `.coreConfirm` presents over the whole window on iOS (a clear full-screen cover, fading in), so it covers the tab and navigation bars and works from inside a `List` section. The confirm action runs after the dialog has closed. |
| 0.2.0 | 2026-11-29 | Form fields (input with help text, select, segment control), list rows, key-value, collapsible section, dividers, skeletons and a loading/error/empty container, dialog and the confirmation modifier, a custom tab bar, and the data table. Moved from Train, with Dynamic Type, SF Symbols in place of Lucide, a hairline on list rows like cards, and `CorePressableStyle` in place of Train's lift. Form and confirmation patterns written down. |
| 0.1.0 | 2026-11-29 | First package. Tokens with Train's dark look (darker canvas, see-through cards, danger `#F87171`), Dynamic Type scale and motion from Scan, flat cards, blueprint, brand, buttons, messages, empty and working states, Settings parts. |
