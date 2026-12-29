import Testing
@testable import WxCore

/// The contrast template's rules, on every built-in theme.
@Suite struct ColorTemplateTests {
    /// What's written on a set When or Who reads on every theme (4.5:1), overdue too.
    @Test func setControlsReadOnEveryTheme() {
        for theme in Theme.all {
            for dark in [false, true] {
                let c = theme.set(dark: dark).colors
                let set = c.setFill, late = c.lateFill
                for (ink, fill) in [(c.setText, set), (c.lateText, late)] {
                    #expect(ColorSystem.M.contrast(ink, fill) >= 4.5, "\(theme.name) \(dark ? "dark" : "light") \(ink)")
                }
            }
        }
    }

    /// Rosé Pine's accent is its gold, not the pink of its completed boxes.
    @Test func theAccentIsNotTheCompletionColour() {
        let c = Theme.named("Rosé Pine").dark.colors
        #expect(ColorTemplate.accent(c) == "#F6C177" && c.solidBase == "#EB6F92")
    }

    /// The detail's large areas stand out from the card, but less than a checkbox does.
    @Test func largeAreasAreSubtlerThanFillsOnEveryTheme() {
        for theme in Theme.all {
            for set in [theme.light, theme.dark] {
                let c = set.colors, area = c.fillArea, on = ColorSystem.M.contrast(area, c.bgRaised)
                #expect(on > 1.05 && on <= ColorSystem.M.contrast(c.fillBase, c.bgRaised), "\(theme.name) \(set.dark ? "dark" : "light"): \(area)")
                #expect(ColorSystem.M.contrast(c.fgSecondary, area) >= ColorSystem.M.contrast(c.fgSecondary, c.fillBase), "\(theme.name)")
            }
        }
    }

    /// Your messages and other people's look different on every theme, and the text on them reads.
    @Test func yourBubbleIsNotTheOthersOnEveryTheme() {
        for theme in Theme.all {
            for set in [theme.light, theme.dark] {
                let c = set.colors, name = "\(theme.name) \(set.dark ? "dark" : "light")", apart = ColorTemplate.apart(c.myBubble, c.fillArea)
                let text = ColorSystem.M.contrast(c.fgPrimary, c.myBubble), cool = ColorTemplate.areaIsAccented(c)
                #expect(text >= 4, "\(name): \(text)")
                #expect(cool == ["Mint", "Purple"].contains(theme.name), "\(name)")
                // Everforest dark's text is too near its bubbles for the whole step: there the text comes first.
                #expect(apart >= (cool || name == "Everforest dark" ? 0.035 : 0.05), "\(name): \(apart)")
            }
        }
    }

    /// An empty checkbox and star stand out on a selected row of every theme, hovered too.
    @Test func emptyControlsShowOnSelectedRowsOfEveryTheme() {
        for theme in Theme.all {
            for set in [theme.light, theme.dark] {
                let c = set.colors
                for drawn in [c.fillOnSelected, c.fillHoverOnSelected] {
                    let on = ColorSystem.M.contrast(drawn, c.bgSelected)
                    #expect(on >= 1.15, "\(theme.name) \(set.dark ? "dark" : "light"): \(drawn) on \(c.bgSelected) is \(on)")
                }
            }
        }
    }

    /// The contrast template: every theme's fills are 8 points of lightness from the card (less where they're colourful) and its
    /// selected row 5 (light: 2), its secondary text and an empty When read on a fill, and a set When's text isn't an empty one's.
    @Test func everyThemeFollowsTheContrastTemplate() {
        for theme in Theme.all {
            for set in [theme.light, theme.dark] {
                let c = set.colors, name = "\(theme.name) \(set.dark ? "dark" : "light")", card = ColorSystem.M.oklch(c.bgRaised).lightness
                let fill = ColorSystem.M.oklch(c.fillBase)
                #expect(fill.chroma < max(0.03, ColorSystem.M.oklch(c.bgRaised).chroma) + 0.003, "\(name)")
                #expect(abs(abs(fill.lightness - card) - ColorTemplate.step(0.08, chroma: fill.chroma, c)) < 0.005, "\(name)")
                #expect(ColorTemplate.apart(c.setFill, c.fillArea) > 0.03, "\(name): set and empty")
                // The page is 4 points under the card (dark: 4.5), so a light selected row is between them.
                let page = ColorSystem.M.oklch(c.bgBase).lightness
                #expect(abs(card - page - (set.dark ? 0.045 : 0.04)) < 0.005, "\(name)")
                // The input and the other sunken areas: 4 points under the page, in the dark a little less.
                #expect(abs(page - ColorSystem.M.oklch(c.bgSunken).lightness - (set.dark ? 0.0325 : 0.04)) < 0.005, "\(name)")
                #expect(abs(abs(ColorSystem.M.oklch(c.bgSelected).lightness - card) - (set.dark ? 0.05 : 0.02)) < 0.005, "\(name)")
                #expect(ColorSystem.M.contrast(c.bgSelected, c.bgBase) > 1.04 && ColorSystem.M.contrast(c.bgSelected, c.bgRaised) > 1.04, "\(name)")
                // Soft primary text: 4.5 would make the secondary the same.
                let target = ["Everforest dark", "Ayu light"].contains(name) ? 3.4 : name == "Classic dark" ? 3.8 : 4.5
                #expect(ColorSystem.M.contrast(c.fgSecondary, c.fillBase) >= target && ColorSystem.M.contrast(c.pills, c.fillBase) >= target, "\(name)")
                #expect(ColorSystem.M.contrast(c.fgPrimary, c.fgSecondary) >= 1.15, "\(name)")
                let ink = ColorSystem.M.oklch(ColorTemplate.accent(c)).chroma, empty = ColorSystem.M.oklch(c.pills).chroma
                #expect(ink > empty + 0.03, "\(name): \(ColorTemplate.accent(c)) and \(c.pills)")
            }
        }
    }
}
