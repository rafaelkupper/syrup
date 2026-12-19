import Foundation
import Testing
@testable import Syrup

struct CommandLineInstallAndSettingsTests {
    @Test func helperPathPointsToContentsHelpersSyrupAndQuotesSingleQuotesSafely() {
        let helperURL = CommandLineInstall.helperURL()
        #expect(helperURL.path(percentEncoded: false).hasSuffix("/Contents/Helpers/syrup"))
        #expect(CommandLineInstall.helperPath() == helperURL.path(percentEncoded: false))

        let spacedBundle = URL(filePath: "/Users/O'Brien/My Apps/Syrup.app", directoryHint: .isDirectory)
        #expect(CommandLineInstall.helperPath(bundleURL: spacedBundle)
            == "/Users/O'Brien/My Apps/Syrup.app/Contents/Helpers/syrup")

        #expect(CommandLineInstall.shellSingleQuoted("/Applications/Syrup.app/Contents/Helpers/syrup")
            == "'/Applications/Syrup.app/Contents/Helpers/syrup'")
        #expect(CommandLineInstall.shellSingleQuoted("/Users/O'Brien/My Apps/Syrup.app/Contents/Helpers/syrup")
            == "'/Users/O'\\''Brien/My Apps/Syrup.app/Contents/Helpers/syrup'")

        let command = CommandLineInstall.installCommand(
            helperPath: "/Users/O'Brien/Applications/Syrup.app/Contents/Helpers/syrup"
        )
        #expect(command == #"mkdir -p "$HOME/.local/bin" && ln -s '/Users/O'\''Brien/Applications/Syrup.app/Contents/Helpers/syrup' "$HOME/.local/bin/syrup""#)
        #expect(command?.contains("sudo") == false)
        #expect(command?.contains("-f") == false)
    }

    @Test func installCommandReturnsNilForTranslocatedOrEmptyPaths() {
        let translocated = "/private/var/folders/xx/yy/T/AppTranslocation/ABC123/d/Syrup.app/Contents/Helpers/syrup"
        #expect(CommandLineInstall.isTranslocated(path: translocated))
        #expect(CommandLineInstall.isTranslocated(path: "/Applications/Syrup.app/Contents/Helpers/syrup") == false)
        #expect(CommandLineInstall.installCommand(helperPath: translocated) == nil)
        #expect(CommandLineInstall.installCommand(helperPath: "   ") == nil)
    }

    @Test func automationSettingsCopyStatesSecurityAndMachineLocalDisclosures() {
        #expect(AutomationSettingsCopy.sectionTitle == "Automation")
        #expect(AutomationSettingsCopy.deepLinksTitle.contains("syrup://"))
        #expect(AutomationSettingsCopy.deepLinksDetail.localizedCaseInsensitiveContains("webpage"))
        #expect(AutomationSettingsCopy.deepLinksStartDictationDetail.localizedCaseInsensitiveContains("copy"))
        #expect(AutomationSettingsCopy.deepLinksStartDictationDetail.localizedCaseInsensitiveContains("microphone"))
        #expect(AutomationSettingsCopy.commandLineDetail.localizedCaseInsensitiveContains("same-user"))
        #expect(AutomationSettingsCopy.translocationNotice.contains("Applications"))
        #expect(AutomationSettingsCopy.footer.localizedCaseInsensitiveContains("this Mac"))
    }
}
