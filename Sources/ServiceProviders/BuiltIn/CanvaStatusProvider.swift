struct CanvaStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.canva
    let transport: any HTTPTransport
}
