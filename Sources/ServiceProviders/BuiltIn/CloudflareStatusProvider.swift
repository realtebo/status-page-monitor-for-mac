struct CloudflareStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.cloudflare
    let transport: any HTTPTransport
}
