struct GitHubStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.github
    let transport: any HTTPTransport
}
