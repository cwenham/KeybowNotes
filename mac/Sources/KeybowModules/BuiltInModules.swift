import KeybowAI
import KeybowCalendar
import KeybowData
import KeybowHome
import KeybowDisplay
import KeybowKit
import KeybowLocation
import KeybowQuotes
import KeybowStopwatch
import KeybowSystem
import KeybowWindows

/// Every module built in, for each host — the app, the command line — to
/// register before it reads an outline. Adding a module is a line here and a
/// dependency in Package.swift.
public enum BuiltInModules {
    public static func registerAll(host: ModuleHost) {
        ModuleRegistry.shared.register(StopwatchModule(), host: host)
        ModuleRegistry.shared.register(ClaudeModule(), host: host)
        ModuleRegistry.shared.register(DeepSeekModule(), host: host)
        ModuleRegistry.shared.register(DataModule(), host: host)
        ModuleRegistry.shared.register(LocationModule(), host: host)
        ModuleRegistry.shared.register(QuoteModule(), host: host)
        ModuleRegistry.shared.register(FileModule(), host: host)
        ModuleRegistry.shared.register(DisplayModule(), host: host)
        ModuleRegistry.shared.register(AskModule(), host: host)
        ModuleRegistry.shared.register(WindowModule(), host: host)
        ModuleRegistry.shared.register(ExposeModule(), host: host)
        ModuleRegistry.shared.register(SpacesModule(), host: host)
        ModuleRegistry.shared.register(HomeAssistantModule(), host: host)
        ModuleRegistry.shared.register(AgendaModule(), host: host)
        ModuleRegistry.shared.register(VolumeModule(), host: host)
        ModuleRegistry.shared.register(MicrophoneModule(), host: host)
        ModuleRegistry.shared.register(BrightnessModule(), host: host)
        ModuleRegistry.shared.register(RadioModule(), host: host)
        ModuleRegistry.shared.register(AppearanceModule(), host: host)
        ModuleRegistry.shared.register(StayAwakeModule(), host: host)
        ModuleRegistry.shared.register(FocusModule(), host: host)
        ModuleRegistry.shared.register(CPUModule(), host: host)
        ModuleRegistry.shared.register(CPUTemperatureModule(), host: host)
    }
}
