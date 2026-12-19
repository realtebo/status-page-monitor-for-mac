struct MongoDBStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.mongodb
    let transport: any HTTPTransport
}
