import Foundation

/// A broad kind of spending. A hint only: the app maps it onto its own categories.
enum ExpenseCategoryHint: String, CaseIterable, Codable, Sendable {
    case food
    case groceries
    case drinks
    case transport
    case fuel
    case travel
    case lodging
    case entertainment
    case shopping
    case utilities
    case rent
    case home
    case health
    case gifts
    case education
    case subscriptions
    case pets
    case other

    /// One plain phrase per category for prompts and embedding anchors.
    var promptDescription: String {
        switch self {
        case .food: "restaurants, takeout, meals, snacks"
        case .groceries: "supermarket and household food shopping"
        case .drinks: "coffee, bars, beer, wine, cocktails"
        case .transport: "taxi, ride share, trains, buses, parking"
        case .fuel: "petrol, gas or diesel for a vehicle"
        case .travel: "flights, tours, visas, luggage"
        case .lodging: "hotels, hostels, vacation rentals"
        case .entertainment: "movies, concerts, games, events, streaming"
        case .shopping: "clothes, electronics, general purchases"
        case .utilities: "electricity, water, internet, phone, gas bills"
        case .rent: "rent, mortgage, deposits"
        case .home: "furniture, cleaning, repairs, home maintenance"
        case .health: "doctor, pharmacy, gym, wellness"
        case .gifts: "presents, flowers, donations"
        case .education: "school, tuition, lessons, textbooks"
        case .subscriptions: "software, news and other subscriptions"
        case .pets: "pet food, vet, pet care"
        case .other: "anything else"
        }
    }
}
