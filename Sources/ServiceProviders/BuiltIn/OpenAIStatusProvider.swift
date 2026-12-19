struct OpenAIStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.openai
    let transport: any HTTPTransport
}
