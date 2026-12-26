# 0021 · Weather

Accepted December 23, 2026, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md), which recorded the maintainer's approval of location permission and the Open-Meteo service.

## Context

The notch Calendar module shows today's schedule, and a glance at the weather belongs beside it. Weather needs a location and a forecast service. Eave has no paid services, no API keys and no location use before 2.6, and its privacy rules keep personal data out of logs and off the network unless a feature needs it.

## Decision

### Service

- Forecasts come from Open-Meteo's free, keyless `https://api.open-meteo.com/v1/forecast` endpoint over the existing `network.client` entitlement. There's no account, key or cost.
- One request asks for the current temperature, WMO weather code and day or night, and today's high, low, highest precipitation chance, sunrise and sunset, with `timezone=auto` and `forecast_days=1`.
- Eave always asks for Celsius and converts for display. The unit follows the locale's measurement system (°F for the US system) unless **Temperature** in Settings → Notch → Calendar and weather picks °C or °F.
- The request runs on an ephemeral `URLSession` with no URL cache, cookies or credentials. It accepts only an HTTP 200 response of at most 256 KB from the Open-Meteo host.
- `OpenMeteo`, `WeatherCondition`, `WeatherUnit` and `WeatherCadence` in `EaveDomain/Weather.swift` are pure and tested. `NotchWeather` (app target) injects the location source, the HTTP fetch, the defaults store and the clock.

### Privacy

- Weather is off by default. Turning on **Show weather beside today's schedule** is the explicit action that asks macOS for When In Use location, once. Eave never asks at launch or from a background path.
- Core Location runs with `kCLLocationAccuracyReduced`. Each fix is rounded to two decimal places (about 1 km) inside the Core Location callback, before it reaches any other code. The rounded coordinates appear only in the request URL. They're never stored, cached or logged.
- The cached forecast (`notch.calendar.weatherCache` in the app's defaults) holds the readings, the fetch time and the forecast's time zone name, but no coordinates. Turning weather off deletes it and the last attempt time.
- When location is denied, weather stays off and Settings offers Privacy & Security → Location Services. The rest of the notch works unchanged.

### Cadence

- At most one request an hour, whether it succeeds or fails (`WeatherCadence.interval`). The last attempt time persists, so relaunching doesn't add requests.
- Requests run only while weather is on, location is allowed, and the notch is enabled and running. The hourly wait is a `Task.sleep` with a five-minute tolerance. Nothing runs while the notch is off.
- On failure the cached forecast stays. After 75 minutes the module notes its age ("Updated 2 h ago" in the tooltip and VoiceOver). After six hours, or once the forecast's own day has ended, it's hidden rather than shown as current.

### Surfaces

- The Calendar module shows the symbol, temperature, high and low, and the chance of precipitation (20 % or more) beside "Today". The tooltip adds sunrise, sunset, the age and the source.
- An optional ambient `WeatherActivityProvider` (`eave.weather`, 72 points, opens Calendar) shows the symbol and temperature on the closed tab. It's off by default and follows the ADR 0017 priority rules, so it never displaces the timer or another live activity.
- WMO codes map to SF Symbols in `WeatherCondition`, with night variants for clear, partly cloudy and showers, and words for VoiceOver so the symbol is never the only signal.

## Alternatives considered

- **WeatherKit.** It needs a paid developer team's capability and an Apple ID-bound JWT service. Eave has neither.
- **Full-accuracy location.** A forecast doesn't need it, and reduced accuracy asks less of the person.
- **IP geolocation.** It would send the IP address to another service and needs no consent, which is worse for privacy, not better.
- **Refreshing on every module open.** Hourly is plenty for a glance and keeps requests predictable.

## Consequences

- The person sees a macOS location prompt the first time they turn weather on.
- Open-Meteo learns an approximate location and the Mac's IP address about once an hour while weather is on and the notch runs.
- When Open-Meteo is unreachable, weather disappears after six hours. Nothing else depends on it.
