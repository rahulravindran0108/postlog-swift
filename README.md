# PostlogAnalytics

A lightweight analytics library for SwiftUI applications that sends events to the Postlog analytics backend.

## Features

- 🔑 Simple API key authentication
- 👤 User identification with custom properties
- 📊 Event tracking with custom metadata
- 📱 Works on iOS, macOS, watchOS, and tvOS
- 🧵 Thread-safe asynchronous operations
- ⚡️ Lightweight with no external dependencies

## Requirements

- iOS 14.0+ / macOS 11.0+ / watchOS 7.0+ / tvOS 14.0+
- Swift 5.5+
- Xcode 13.0+

## Installation

Add the package in Xcode with File > Add Package Dependencies, or in `Package.swift`:

```swift
.package(url: "https://github.com/rahulravindran0108/postlog-swift.git", from: "0.1.0")
```

## Usage

Initialize with your API key when the app starts:

```swift
import PostlogAnalytics

PostlogAnalytics.shared.initialize(token: "YOUR_API_KEY")
```

Identify a user before their events. Values must be text, numbers or true/false:

```swift
PostlogAnalytics.shared.identify(userId: "user123", project: "household", properties: ["plan": "pro"])
```

Track events:

```swift
PostlogAnalytics.shared.track(
    name: "purchase_completed",
    channel: "transactions",
    project: "household",
    userId: "user123",
    tags: ["price": 9.99]
)
```

## Delivery

Requests are saved on the device and sent one at a time, in order. One that fails because
of the network or the server is tried again, also on later launches, for up to 7 days and
200 requests. Each event carries an ID, so a repeat is saved once. A request the API refuses
(a 4xx answer) is dropped. A completion handler, if you pass one, reports the first attempt.

## Experiments

Load them at launch and after sign-in. The call waits 2 seconds at most, then the last
saved answer (or your defaults) stays in place:

```swift
await PostlogAnalytics.shared.loadExperiments(userId: "user123", project: "household")

let steps = PostlogAnalytics.shared.config("short_onboarding")?["steps"] as? Int ?? 5
let variant = PostlogAnalytics.shared.variant("short_onboarding") // "control", "short" or nil
```

Call `clearExperiments()` at sign-out. Configs can be read by anyone with your API key, so
keep secrets out of them.

## License

PostlogAnalytics is available under the MIT license. See the LICENSE file for more information.
