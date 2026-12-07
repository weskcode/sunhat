//
//  AppSupportLinks.swift
//  SunHat
//

import Foundation

enum AppSupportLinks {
    static let supportEmail = "weskcode@duck.com"
    static let feedbackEmail = "weskcode@duck.com"
    static let privacyEmail = "weskcode@duck.com"

    static let privacyPolicyURL = URL(string: "https://sunhat.apphq.online/privacy")!
    static let termsOfServiceURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6758644150?action=write-review")!

    static func mailURL(to email: String, subject: String, body: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email

        var queryItems = [
            URLQueryItem(name: "subject", value: subject)
        ]

        if let body {
            queryItems.append(URLQueryItem(name: "body", value: body))
        }

        components.queryItems = queryItems
        return components.url
    }
}
