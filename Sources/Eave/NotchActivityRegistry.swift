import Foundation

// Shared by every Eave 2.6 · Notch Platform stream, one line each. Replace only your own commented line with the real
// registration; don't reorder or edit other lines, so parallel branches merge cleanly. Registration order doesn't
// affect what the tab shows: priority and recency do (ADR 0017).

/// Registers every closed-tab activity provider. Called once from `NotchController.init`, for the app and for gallery
/// renders, so providers must be side-effect free until their state changes. Pass providers what they need from
/// `controller.context` or a stream service such as `controller.shelf`; never the controller itself.
@MainActor
func registerNotchActivityProviders(in center: NotchActivityCenter, for controller: NotchController) {
    // Built-ins (live activities stream): NotchActivityProviders.swift
    center.register(TimerActivityProvider(context: controller.context))
    center.register(DeadlineActivityProvider(context: controller.context))
    // Live activities stream: camera and microphone in use, battery, Focus mode, meeting soon (NotchSystemActivities.swift)
    center.register(SystemActivityProvider(context: controller.context))
    // Shell stream: drag in progress over the notch (NotchInteraction.swift)
    center.register(InteractionActivityProvider(interaction: controller.interaction))
    // Calendar and weather stream: current weather (NotchWeather.swift)
    center.register(WeatherActivityProvider(weather: controller.weather))
    // Focus tools stream: stopwatch and keep-awake (FocusTools.swift)
    center.register(FocusToolsActivityProvider(tools: controller.focusTools))
    // Shelf stream: items on the shelf (ShelfStore.swift)
    center.register(ShelfActivityProvider(shelf: controller.shelf))
    // Clipboard and notes stream: just copied (ClipboardHistory.swift)
    center.register(ClipboardActivityProvider(history: controller.clipboard))
    // Media and system stream: now playing (SystemStats.swift)
    center.register(MediaActivityProvider(music: controller.music, stats: controller.systemStats))
    // Agents stream: agent runs reported through eave:// (AgentActivity.swift)
    center.register(AgentActivityProvider(agents: controller.agents))
    // Peeks (ADR 0023): transient events on the closed island, and their sources (NotchPeeks.swift, NotchPeekSources.swift)
    center.register(center.peeks)
    registerNotchPeekSources(in: center.peeks, for: controller)
}
