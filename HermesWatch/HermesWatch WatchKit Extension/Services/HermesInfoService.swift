// HermesInfoService.swift
//
// What the agent on the Mac is actually running: profile, model, provider.
//
// Why this is read-only: Hermes' API server serves exactly one virtual model
// ("hermes-agent"), so a client cannot pick a model per request. The real choice
// lives in ~/.hermes/config.yaml on the Mac. Rather than show a picker that does
// nothing, this shows the truth.

import Foundation
import Combine

@MainActor
final class HermesInfoService: ObservableObject {
    struct Info: Decodable, Equatable {
        var profile: String?
        var model: String?
        var provider: String?
        var gatewayModel: String?
        var profiles: [String]?

        enum CodingKeys: String, CodingKey {
            case profile, model, provider, profiles
            case gatewayModel = "gateway_model"
        }
    }

    @Published private(set) var info: Info?
    @Published private(set) var isLoading = false
    @Published private(set) var errorText: String?

    func load() async {
        guard let url = URL(string: Config.voiceBridgeBaseURL + "/info") else { return }
        isLoading = true
        defer { isLoading = false }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            info = try JSONDecoder().decode(Info.self, from: data)
            errorText = nil
        } catch {
            errorText = "Can't read the Mac's config"
        }
    }
}
