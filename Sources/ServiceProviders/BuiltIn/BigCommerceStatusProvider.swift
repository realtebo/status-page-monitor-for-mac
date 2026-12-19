struct BigCommerceStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.bigcommerce
    let transport: any HTTPTransport
}
