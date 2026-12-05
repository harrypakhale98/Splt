import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SpltCore
import UniformTypeIdentifiers
import Vision

// Scores how the app catches payments for To Split: bank texts and receipt emails, screenshots, and
// repeats of one payment. Built from the app's own Shared/Inbox sources by run.sh, and run on the Mac,
// which reads text with the same Vision engine as the phone. Every case here is made up.
// See Tools/CaptureBench/README.md.

let usage = """
    capture-bench texts            Bank texts and receipt emails through the text reader.
    capture-bench shots [--show]   Drawn screenshots through the screenshot reader.
    capture-bench dupes            Repeats of one payment, and real payments that only look alike.
    capture-bench photos <folder>  Receipt photos with answer files, such as Tools/ReceiptBench/run.sh make draws.
    capture-bench all              texts, shots and dupes.
    Cases marked fresh were written after the rules were tuned. They are scored on their own.
    """

// MARK: - Texts

/// One bank text, notification or email body, with the right answer.
/// `amount` nil means the right thing is to capture nothing (money in, refund, code, bill payment).
struct TextCase {
    var text: String
    var local: String
    var amount: String?
    var currency: String?
    var merchant: String?
    var note: String = ""
}

func money(_ amount: String?, _ code: String?) -> Money? {
    guard let amount, let code, let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
    return PaymentAmount.money(value, currencyCode: code)
}

let textCases: [TextCase] = [
    // United States
    .init(text: "Chase: You made a $45.00 transaction with BLUE BOTTLE COFFEE on your card ending in 1234.", local: "USD", amount: "45.00", currency: "USD", merchant: "Blue Bottle Coffee"),
    .init(text: "Chase: A $1,234.56 transaction with DELTA AIR LINES was made on your credit card ending in 4821.", local: "USD", amount: "1234.56", currency: "USD", merchant: "Delta Air Lines"),
    .init(text: "Bank of America: Your debit card ending in 9910 was used for $23.17 at TRADER JOE'S #552 on 12/03.", local: "USD", amount: "23.17", currency: "USD", merchant: "Trader Joe"),
    .init(text: "Wells Fargo card purchase: $67.89 at WHOLE FOODS MARKET on 12/03/2026 7:42 PM. Reply HELP for help.", local: "USD", amount: "67.89", currency: "USD", merchant: "Whole Foods"),
    .init(text: "Capital One: A charge of $112.40 was made at SHELL OIL 57444 on your Venture card. Available credit: $4,887.60", local: "USD", amount: "112.40", currency: "USD", merchant: "Shell"),
    .init(text: "AMEX: Large purchase approved: $2,340.00 at APPLE STORE #R123 on 12/03/26.", local: "USD", amount: "2340.00", currency: "USD", merchant: "Apple Store"),
    .init(text: "Citi Alert: A $9.99 purchase was made at NETFLIX.COM on card ending 3344.", local: "USD", amount: "9.99", currency: "USD", merchant: "Netflix"),
    .init(text: "Discover: Transaction of $54.20 at TARGET 00012345 on 12/03 was approved.", local: "USD", amount: "54.20", currency: "USD", merchant: "Target"),
    .init(text: "Venmo: You paid Alex Kim $25.00 for pizza", local: "USD", amount: "25.00", currency: "USD", merchant: "Alex Kim"),
    .init(text: "Venmo: Alex Kim paid you $25.00 for pizza", local: "USD", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "Cash App: Jordan sent you $40", local: "USD", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "Zelle: You sent $150.00 to Maria Lopez. Ref# 8F3K2", local: "USD", amount: "150.00", currency: "USD", merchant: "Maria Lopez"),
    .init(text: "Zelle: Maria Lopez sent you $150.00.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "PayPal: You sent a payment of $32.00 USD to Sam Reed.", local: "USD", amount: "32.00", currency: "USD", merchant: "Sam Reed"),
    .init(text: "Chase: Your $20.00 refund from AMAZON.COM has posted.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "refund"),
    .init(text: "Bank of America: A credit of $35.00 from UBER *TRIP was posted to your account ending 9910.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "credit"),
    .init(text: "Capital One: A reversal of $12.50 for your purchase at STARBUCKS was posted to your account.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "reversal"),
    .init(text: "Chase: Your return credit of $64.99 for your purchase at NORDSTROM has posted.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "return credit"),
    .init(text: "Discover: Your pending transaction of $85.00 at CHEVRON 0091 has posted as $52.37.", local: "USD", amount: "52.37", currency: "USD", merchant: "Chevron", note: "pre-auth then posted"),
    .init(text: "Chase: Your available balance is $1,234.56. A $45.00 purchase at CVS was made.", local: "USD", amount: "45.00", currency: "USD", merchant: "CVS", note: "balance first"),
    .init(text: "Amex: Your payment of $500.00 was received. Thank you.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "card bill paid"),
    .init(text: "Chase: Your statement balance of $1,200.00 is due on 12/15.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "statement"),
    .init(text: "Your Chase verification code is 123456. Don't share it with anyone.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "code"),
    .init(text: "Thanks for riding with Uber. Total $23.45 charged to Visa ending 1234.", local: "USD", amount: "23.45", currency: "USD", merchant: "Uber"),
    .init(text: "DoorDash: Your order from Chipotle is confirmed. Total paid: $28.40", local: "USD", amount: "28.40", currency: "USD", merchant: "Chipotle"),
    .init(text: "Starbucks: You paid $5.75 with your Starbucks Card at Starbucks Market St.", local: "USD", amount: "5.75", currency: "USD", merchant: "Starbucks"),
    .init(text: "Lyft: Your ride cost $18.20, charged to your Visa ending 1234.", local: "USD", amount: "18.20", currency: "USD", merchant: "Lyft"),
    .init(text: "Airbnb: Payment of $1,840.00 USD for your stay in Lisbon was charged.", local: "USD", amount: "1840.00", currency: "USD", merchant: "Airbnb"),
    .init(text: "You spent $38.00 at Hotpot Garden with your card ending 2201.", local: "USD", amount: "38.00", currency: "USD", merchant: "Hotpot Garden"),
    .init(text: "Paid $24.00 at Darwin Brewing Co with Apple Card.", local: "USD", amount: "24.00", currency: "USD", merchant: "Darwin Brewing"),
    .init(text: "Card purchase of $15.00 at Coffee Offerings on 12/03.", local: "USD", amount: "15.00", currency: "USD", merchant: "Coffee Offerings"),
    .init(text: "BURGERS 2GO: $14.50 charged to your card ending 1234.", local: "USD", amount: "14.50", currency: "USD", merchant: "Burgers 2go"),
    .init(text: "Netflix: We charged $15.49 to your card ending 1234.", local: "USD", amount: "15.49", currency: "USD", merchant: "Netflix"),
    .init(text: "Hotel Marriott: A $200.00 hold was placed and you were charged $189.00 at checkout.", local: "USD", amount: "189.00", currency: "USD", merchant: "Marriott", note: "hold then charge"),
    // United Kingdom
    .init(text: "You spent £12.40 at Pret A Manger", local: "GBP", amount: "12.40", currency: "GBP", merchant: "Pret A Manger"),
    .init(text: "Paid £8.50 at TfL Travel Charge", local: "GBP", amount: "8.50", currency: "GBP", merchant: "TfL"),
    .init(text: "Barclays: A payment of £1,250.00 to LANDLORD LTD was made from your account ending 4321.", local: "GBP", amount: "1250.00", currency: "GBP", merchant: "Landlord Ltd"),
    .init(text: "Ben sent you £20", local: "GBP", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "HSBC: Your card ending 1111 was used for a transaction of £45.99 at TESCO STORES 2234 on 03Dec.", local: "GBP", amount: "45.99", currency: "GBP", merchant: "Tesco"),
    .init(text: "Paid €45.00 at Café de Flore (£38.92)", local: "GBP", amount: "45.00", currency: "EUR", merchant: "Café de Flore", note: "foreign, both shown"),
    .init(text: "Refund of £9.99 from Spotify", local: "GBP", amount: nil, currency: nil, merchant: nil, note: "refund"),
    .init(text: "Your Monzo balance is £1,402.18. You spent £6.80 at Gail's Bakery.", local: "GBP", amount: "6.80", currency: "GBP", merchant: "Gail", note: "balance first"),
    // Euro and the rest of Europe
    .init(text: "Paid 1.234,56 € at MediaMarkt", local: "EUR", amount: "1234.56", currency: "EUR", merchant: "MediaMarkt"),
    .init(text: "Card payment of 12,50 € at Café Lisboa was charged.", local: "EUR", amount: "12.50", currency: "EUR", merchant: "Café Lisboa"),
    .init(text: "You spent 1\u{202F}234,56\u{00A0}€ at Fnac Paris", local: "EUR", amount: "1234.56", currency: "EUR", merchant: "Fnac", note: "French grouping (narrow no-break space)"),
    .init(text: "You spent 2 450,00 € at Galeries Lafayette", local: "EUR", amount: "2450.00", currency: "EUR", merchant: "Galeries Lafayette", note: "French grouping (space)"),
    .init(text: "You spent 45.00 CHF at Migros Zürich.", local: "CHF", amount: "45.00", currency: "CHF", merchant: "Migros"),
    .init(text: "Payment of CHF 1'234.50 at Jelmoli was charged.", local: "CHF", amount: "1234.50", currency: "CHF", merchant: "Jelmoli", note: "Swiss grouping"),
    .init(text: "Paid 450 kr at ICA Maxi", local: "SEK", amount: "450", currency: "SEK", merchant: "ICA Maxi"),
    .init(text: "Du hast 23,50 € bei REWE bezahlt.", local: "EUR", amount: "23.50", currency: "EUR", merchant: "REWE", note: "German"),
    // India
    .init(text: "Rs.1,250.00 debited from A/c XX4821 on 03-12-26 to VPA swiggy@icici (UPI Ref No 433812345678). Avl Bal Rs.23,456.78 -HDFC Bank", local: "INR", amount: "1250.00", currency: "INR", merchant: "swiggy"),
    .init(text: "INR 2,500.00 spent on ICICI Bank Card XX9002 on 03-Dec-26 at AMAZON PAY IN. Avl Lmt: INR 1,23,456.00. To dispute, call 18001080", local: "INR", amount: "2500.00", currency: "INR", merchant: "Amazon"),
    .init(text: "Dear Customer, your A/c XXXXX1234 is debited with INR 499.00 on 03/12/2026 towards NETFLIX. Avl bal INR 10,234.55 -SBI", local: "INR", amount: "499.00", currency: "INR", merchant: "Netflix"),
    .init(text: "₹350 paid to Rahul Sharma via UPI. UPI Ref 433812 -Kotak", local: "INR", amount: "350", currency: "INR", merchant: "Rahul Sharma"),
    .init(text: "Your a/c no. XXXXXXXX1234 is credited by Rs.5,000.00 on 03-12-26 by a/c linked to VPA priya@okaxis (UPI Ref no 433812). -SBI", local: "INR", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "Rs.2000 has been debited from your account for a failed transaction. It will be reversed in 3 days.", local: "INR", amount: nil, currency: nil, merchant: nil, note: "failed"),
    .init(text: "Your OTP for transaction of Rs.4,999 at FLIPKART is 482913. Do not share.", local: "INR", amount: nil, currency: nil, merchant: nil, note: "code"),
    .init(text: "Txn of INR 1,10,000.00 done on HDFC Bank Credit Card XX4433 at MAKEMYTRIP on 2026-12-03:10:21:44. Avl Lmt INR 3,90,000", local: "INR", amount: "110000.00", currency: "INR", merchant: "MakeMyTrip"),
    .init(text: "Sent Rs.120.00 From HDFC Bank A/C x1234 To Chai Point On 03/12/26 Ref 433812345678", local: "INR", amount: "120.00", currency: "INR", merchant: "Chai Point"),
    .init(text: "Rs.450 spent on your SBI Credit Card ending 5678 at ZOMATO on 03/12/26. Trxn. Ref. no. 12345", local: "INR", amount: "450", currency: "INR", merchant: "Zomato"),
    .init(text: "Amount of Rs 1,499.00 auto-debited for Spotify mandate on 03-12-26.", local: "INR", amount: "1499.00", currency: "INR", merchant: "Spotify"),
    .init(text: "Avl Bal: INR 5,000.00. INR 250.00 debited from A/c XX12 at BLINKIT on 03-12-26.", local: "INR", amount: "250.00", currency: "INR", merchant: "Blinkit", note: "balance first"),
    .init(text: "Dear Customer, Rs.640.00 has been refunded to your A/c XX12 for your purchase at MYNTRA.", local: "INR", amount: nil, currency: nil, merchant: nil, note: "refund"),
    .init(text: "Rs 800 received from Anil Kumar. Paid via PhonePe.", local: "INR", amount: nil, currency: nil, merchant: nil, note: "money in"),
    // Dollar countries and Asia
    .init(text: "DBS: A transaction of SGD 45.60 was made with your DBS card ending 1234 on 03 Dec at GRAB*RIDE.", local: "SGD", amount: "45.60", currency: "SGD", merchant: "Grab"),
    .init(text: "CommBank: You spent $67.20 at Woolworths Metro", local: "AUD", amount: "67.20", currency: "AUD", merchant: "Woolworths"),
    .init(text: "TD: A purchase of $89.99 was made at COSTCO WHOLESALE", local: "CAD", amount: "89.99", currency: "CAD", merchant: "Costco"),
    .init(text: "Paid A$45.00 at Bondi Icebergs", local: "USD", amount: "45.00", currency: "AUD", merchant: "Bondi Icebergs", note: "A$ abroad"),
    .init(text: "Paid S$12.80 at Toast Box", local: "INR", amount: "12.80", currency: "SGD", merchant: "Toast Box", note: "S$ abroad"),
    .init(text: "Paid HK$120.00 at Tim Ho Wan", local: "GBP", amount: "120.00", currency: "HKD", merchant: "Tim Ho Wan", note: "HK$ abroad"),
    .init(text: "Paid C$32.00 at Tim Hortons", local: "USD", amount: "32.00", currency: "CAD", merchant: "Tim Hortons", note: "C$ abroad"),
    .init(text: "Paid ¥4,500 at Ichiran Shibuya", local: "JPY", amount: "4500", currency: "JPY", merchant: "Ichiran"),
    .init(text: "Paid R$ 45,90 at Padaria Bella Paulista", local: "USD", amount: "45.90", currency: "BRL", merchant: "Padaria", note: "R$ abroad"),
    .init(text: "Paid ₩15,000 at Olive Young", local: "USD", amount: "15000", currency: "KRW", merchant: "Olive Young"),
    .init(text: "You paid Mex$250.00 at OXXO", local: "USD", amount: "250.00", currency: "MXN", merchant: "OXXO", note: "Mex$ abroad"),
    .init(text: "Paid ¥4,500 at Ichiran Shibuya", local: "CNY", amount: "4500", currency: "JPY", merchant: "Ichiran", note: "yen sign on a CNY phone"),
    .init(text: "Paid ¥45.50 at Luckin Coffee Sanlitun", local: "CNY", amount: "45.50", currency: "CNY", merchant: "Luckin", note: "yuan sign on a CNY phone"),
    .init(text: "You spent $12.00 at Tours 4 Less Kiosk. Card ending 8812.", local: "USD", amount: "12.00", currency: "USD", merchant: "Tours", note: "rs inside a word"),
    // Receipt email bodies, as a Shortcuts Email automation passes them
    .init(text: "Order Confirmation for Sam from Chipotle\nBurrito Bowl $12.85\nChips & Queso $5.40\nSubtotal $18.25\nFees & Estimated Tax $3.15\nDasher Tip $4.00\nTotal $25.40\nCharged to Visa ending in 1234", local: "USD", amount: "25.40", currency: "USD", merchant: "Chipotle", note: "email, items before total"),
    .init(text: "Thanks for riding with Jane!\nLyft fare (12.4mi, 23m 10s) $21.30\nTip $4.00\nTotal charged $25.30\nVisa *1234", local: "USD", amount: "25.30", currency: "USD", merchant: "Lyft", note: "email, fare before total"),
    .init(text: "Your Amazon.com order #112-3344 has shipped\nAnker USB-C Charger $35.99\nAmazonBasics Cable $9.49\nItem Subtotal: $45.48\nEstimated tax: $3.98\nOrder Total: $49.46\nPayment method: Visa ending in 1234. Your card was charged.", local: "USD", amount: "49.46", currency: "USD", merchant: "Amazon", note: "email, items before total"),
    .init(text: "Your Uber Eats order from Nopalito\nTotal $39.90\n2 x Tacos al pastor $15.00\nGuacamole $8.50\nSubtotal $27.75\nDelivery Fee $2.99\nTip $5.00\nPaid with Visa ••••1234 $39.90", local: "USD", amount: "39.90", currency: "USD", merchant: "Nopalito", note: "email, total first"),
    .init(text: "Paid 120 AED at Carrefour Dubai Mall", local: "AED", amount: "120", currency: "AED", merchant: "Carrefour"),
    .init(text: "Paid KWD 12.500 at Alshaya", local: "KWD", amount: "12.500", currency: "KWD", merchant: "Alshaya", note: "3-decimal currency"),
]

/// Written after the rules were tuned on `textCases`, and never tuned on.
let freshTextCases: [TextCase] = [
    .init(text: "Santander: Card purchase of €23,40 at MERCADONA 1234 on 02/12. Available balance €1.204,55", local: "EUR", amount: "23.40", currency: "EUR", merchant: "Mercadona"),
    .init(text: "You paid $18.75 to Joe's Pizza with Apple Cash.", local: "USD", amount: "18.75", currency: "USD", merchant: "Joe's Pizza"),
    .init(text: "Amex: A charge of $64.00 at BLUE APRON was approved. Your available credit is $9,936.00.", local: "USD", amount: "64.00", currency: "USD", merchant: "Blue Apron"),
    .init(text: "Revolut: Payment of 1 299,00 kr at IKEA Älmhult.", local: "SEK", amount: "1299.00", currency: "SEK", merchant: "IKEA"),
    .init(text: "Your Wise card was used for CHF 2'350.00 at Bucherer Luzern.", local: "GBP", amount: "2350.00", currency: "CHF", merchant: "Bucherer"),
    .init(text: "Kate paid you £15.00 for drinks", local: "GBP", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "Refunded: $42.10 from Best Buy to your card ending 4455.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "refund"),
    .init(text: "HSBC: A reversal of £8.20 from PRET A MANGER has been applied to your account.", local: "GBP", amount: nil, currency: nil, merchant: nil, note: "reversal"),
    .init(text: "Thanks! We received your payment of $250.00 for your Discover card.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "card bill paid"),
    .init(text: "Rs.3,200.00 debited from A/c XX7788 to ZEPTO on 04-12-26. Avl Bal Rs.12,345.00", local: "INR", amount: "3200.00", currency: "INR", merchant: "Zepto"),
    .init(text: "Paid NZ$27.50 at Cafe Hanoi", local: "USD", amount: "27.50", currency: "NZD", merchant: "Cafe Hanoi"),
    .init(text: "Paid ¥38.00 at Heytea Shenzhen", local: "CNY", amount: "38.00", currency: "CNY", merchant: "Heytea"),
    .init(text: "Paid ¥1,200 at FamilyMart", local: "USD", amount: "1200", currency: "JPY", merchant: "FamilyMart"),
    .init(text: "Card ending 9921 charged $7.25 at CORNERSTORE 22 on Dec 3.", local: "USD", amount: "7.25", currency: "USD", merchant: "Cornerstore"),
    .init(text: "You spent $33.00 at Otpauka Grill", local: "USD", amount: "33.00", currency: "USD", merchant: "Otpauka"),
    .init(text: "Purchase of $9.80 at WINERY CAFE approved.", local: "USD", amount: "9.80", currency: "USD", merchant: "Winery Cafe"),
    .init(text: "Your receipt from Sweetgreen\nKale Caesar $13.95\nLemonade $4.50\nSubtotal $18.45\nTax $1.62\nTotal $20.07\nCharged to Mastercard", local: "USD", amount: "20.07", currency: "USD", merchant: nil),
    .init(text: "PayPal: You sent $60.00 USD to Priya Nair.", local: "USD", amount: "60.00", currency: "USD", merchant: "Priya Nair"),
    .init(text: "Your Citi card was used for a $145.20 purchase at COSTCO GAS #0421. Credit limit: $15,000.00", local: "USD", amount: "145.20", currency: "USD", merchant: "Costco"),
    .init(text: "Payment received: $1,000.00 toward your Chase Sapphire card. Thank you!", local: "USD", amount: nil, currency: nil, merchant: nil, note: "card bill paid"),
    .init(text: "Du hast 1 234,00 € bei MediaMarkt bezahlt.", local: "EUR", amount: "1234.00", currency: "EUR", merchant: nil),
    .init(text: "Paid A$ 18.40 at Single O Surry Hills", local: "GBP", amount: "18.40", currency: "AUD", merchant: "Single O"),
    .init(text: "Paid 89 kr at Pressbyrån", local: "NOK", amount: "89", currency: "NOK", merchant: "Pressbyrån"),
    .init(text: "Kotak: Rs 2,000 sent to Meera via UPI on 04-12-26. Bal: Rs 8,500", local: "INR", amount: "2000", currency: "INR", merchant: "Meera"),
    .init(text: "Uber: Your trip on Dec 3 cost $31.40. Charged to Amex ending 1001.", local: "USD", amount: "31.40", currency: "USD", merchant: nil),
    .init(text: "Zelle: Sam Park sent you $75.00", local: "USD", amount: nil, currency: nil, merchant: nil, note: "money in"),
    .init(text: "Capital One: Return credit of $19.99 from ZARA posted.", local: "USD", amount: nil, currency: nil, merchant: nil, note: "return credit"),
    .init(text: "Debit card purchase: $4.50 at SQ *SIGHTGLASS COFFEE on 12/04 08:12 AM", local: "USD", amount: "4.50", currency: "USD", merchant: "Sightglass"),
]
// Draws iPhone-sized payment screenshots with CoreText. Layout is in points; pixels are points x 3.

enum Align { case left, right, center }

enum El {
    case text(String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool = false, gray: Bool = false, align: Align = .left)
    case wrap(String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat, bold: Bool = false, gray: Bool = false)
    case box(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, shade: CGFloat, radius: CGFloat = 12)
}

struct Shot {
    var name: String
    var kind: String
    var widthPx: Int
    var heightPx: Int
    var dark: Bool
    var local: String
    var els: [El]
    /// Accepted right answers; empty means the right reading is "no payment" (a refund, money in).
    var accept: [(String, String)]
    var merchant: String?
    var note: String = ""
    var pts: CGFloat { CGFloat(widthPx) / 3 }

    var texts: [String] {
        els.compactMap {
            switch $0 {
            case .text(let t, _, _, _, _, _, _): t
            case .wrap(let t, _, _, _, _, _, _): t
            case .box: nil
            }
        }
    }
}

func font(_ size: CGFloat, bold: Bool) -> CTFont {
    let base = CTFontCreateUIFontForLanguage(.system, size * 3, nil)!
    return bold ? (CTFontCreateCopyWithSymbolicTraits(base, size * 3, nil, .boldTrait, .boldTrait) ?? base) : base
}

func render(_ shot: Shot) -> CGImage {
    let W = shot.widthPx, H = shot.heightPx
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let bg: CGFloat = shot.dark ? 0 : 0.96
    ctx.setFillColor(CGColor(gray: bg, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    let ink = CGColor(gray: shot.dark ? 1 : 0, alpha: 1)
    let gray = CGColor(gray: shot.dark ? 0.62 : 0.45, alpha: 1)
    func attr(_ s: String, _ size: CGFloat, _ bold: Bool, _ isGray: Bool) -> CFAttributedString {
        let a = [kCTFontAttributeName: font(size, bold: bold), kCTForegroundColorAttributeName: isGray ? gray : ink] as CFDictionary
        return CFAttributedStringCreate(nil, s as CFString, a)!
    }
    for el in shot.els {
        switch el {
        case let .box(x, y, w, h, shade, radius):
            let s = shot.dark ? 0.11 + (1 - shade) * 0.2 : shade
            ctx.setFillColor(CGColor(gray: s, alpha: 1))
            let rect = CGRect(x: x * 3, y: CGFloat(H) - (y + h) * 3, width: w * 3, height: h * 3)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius * 3, cornerHeight: radius * 3, transform: nil))
            ctx.fillPath()
        case let .text(s, x, y, size, bold, isGray, align):
            let line = CTLineCreateWithAttributedString(attr(s, size, bold, isGray))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            var px = x * 3
            if align == .right { px -= width }
            if align == .center { px -= width / 2 }
            ctx.textPosition = CGPoint(x: px, y: CGFloat(H) - y * 3 - ascent)
            CTLineDraw(line, ctx)
        case let .wrap(s, x, y, w, size, bold, isGray):
            let setter = CTFramesetterCreateWithAttributedString(attr(s, size, bold, isGray))
            let rect = CGRect(x: x * 3, y: 0, width: w * 3, height: CGFloat(H) - y * 3)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, ctx)
        }
    }
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// MARK: - Templates

func statusBar(_ w: CGFloat) -> [El] {
    [.text("9:41", x: 46, y: 16, size: 17, bold: true), .text("5G", x: w - 92, y: 18, size: 14, bold: true),
     .text("87", x: w - 40, y: 19, size: 11, bold: true)]
}

func row(_ label: String, _ value: String, y: CGFloat, w: CGFloat) -> [El] {
    [.text(label, x: 36, y: y, size: 17), .text(value, x: w - 36, y: y, size: 17, gray: true, align: .right)]
}

/// Apple Wallet transaction detail.
func walletDetail(_ name: String, w: Int, h: Int, dark: Bool, local: String, merchant: String, place: String,
                  amount: String, when: String, status: String, card: String, rows extra: [(String, String)],
                  accept: [(String, String)], note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("Done", x: W - 24, y: 64, size: 17, bold: true, align: .right),
            .box(x: W / 2 - 40, y: 110, w: 80, h: 80, shade: 0.82, radius: 40),
            .text(merchant, x: W / 2, y: 210, size: 28, bold: true, align: .center),
            .text(place, x: W / 2, y: 250, size: 15, gray: true, align: .center),
            .text(amount, x: W / 2, y: 300, size: 44, bold: true, align: .center),
            .text(when, x: W / 2, y: 362, size: 15, gray: true, align: .center),
            .box(x: 16, y: 410, w: W - 32, h: CGFloat(60 + 46 * extra.count), shade: 1),
            .text(status, x: 36, y: 424, size: 15, bold: true), .text(card, x: 36, y: 446, size: 15, gray: true)]
    var y: CGFloat = 480
    for (l, v) in extra { els += row(l, v, y: y, w: W); y += 46 }
    return Shot(name: name, kind: "wallet detail", widthPx: w, heightPx: h, dark: dark, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

/// Wallet card front with Latest Transactions; the right answer is the newest one.
func walletList(_ name: String, w: Int, h: Int, dark: Bool, local: String, balance: String, available: String,
                txns: [(String, String, String)], accept: [(String, String)], note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("‹ Wallet", x: 16, y: 60, size: 17, bold: true),
            .box(x: 24, y: 100, w: W - 48, h: (W - 48) * 0.63, shade: 0.75, radius: 16),
            .box(x: 16, y: 380, w: (W - 44) / 2, h: 110, shade: 1),
            .text("Card Balance", x: 30, y: 395, size: 15, bold: true), .text(balance, x: 30, y: 422, size: 24, bold: true),
            .text(available, x: 30, y: 456, size: 13, gray: true),
            .box(x: W / 2 + 6, y: 380, w: (W - 44) / 2, h: 110, shade: 1),
            .text("Payment Due", x: W / 2 + 20, y: 395, size: 15, bold: true), .text("Dec 31", x: W / 2 + 20, y: 422, size: 15, gray: true),
            .text("Latest Transactions", x: 20, y: 516, size: 22, bold: true),
            .box(x: 16, y: 556, w: W - 32, h: CGFloat(76 * txns.count), shade: 1)]
    var y: CGFloat = 568
    for (m, sub, amt) in txns {
        els += [.box(x: 30, y: y + 6, w: 44, h: 44, shade: 0.8, radius: 22),
                .text(m, x: 86, y: y, size: 17, bold: true), .text(sub, x: 86, y: y + 24, size: 14, gray: true),
                .text(amt, x: W - 34, y: y, size: 17, align: .right)]
        y += 76
    }
    return Shot(name: name, kind: "wallet list", widthPx: w, heightPx: h, dark: dark, local: local, els: els, accept: accept, merchant: txns.first?.0, note: note)
}

/// A bank app's transaction detail, with the balance on the screen.
func bankDetail(_ name: String, w: Int, h: Int, local: String, bank: String, merchant: String, amount: String,
                balanceLabel: String, balance: String, rows extra: [(String, String)], accept: [(String, String)], note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("‹ Accounts", x: 16, y: 60, size: 17), .text(bank, x: W / 2, y: 60, size: 17, bold: true, align: .center),
            .box(x: 16, y: 100, w: W - 32, h: 96, shade: 1),
            .text(balanceLabel, x: 32, y: 114, size: 15, gray: true), .text(balance, x: 32, y: 140, size: 28, bold: true),
            .text("Transaction Details", x: 20, y: 222, size: 22, bold: true),
            .box(x: 16, y: 262, w: W - 32, h: CGFloat(150 + 46 * extra.count), shade: 1),
            .text(merchant, x: 32, y: 278, size: 22, bold: true), .text(amount, x: 32, y: 316, size: 34, bold: true)]
    var y: CGFloat = 380
    for (l, v) in extra { els += row(l, v, y: y, w: W); y += 46 }
    return Shot(name: name, kind: "bank detail", widthPx: w, heightPx: h, dark: false, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

/// Lock Screen with stacked notifications; the right answer is the top (newest) one.
func lockScreen(_ name: String, w: Int, h: Int, local: String, notes: [(String, String, String)], accept: [(String, String)],
                merchant: String?, note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els: [El] = [.text("Thursday 4 December", x: W / 2, y: 70, size: 20, bold: true, align: .center),
                     .text("9:41", x: W / 2, y: 98, size: 88, bold: true, align: .center)]
    var y: CGFloat = 420
    for (app, title, body) in notes {
        els += [.box(x: 10, y: y, w: W - 20, h: 108, shade: 0.88, radius: 22),
                .box(x: 24, y: y + 14, w: 38, h: 38, shade: 0.6, radius: 9),
                .text(title, x: 74, y: y + 12, size: 15, bold: true), .text("now", x: W - 26, y: y + 12, size: 13, gray: true, align: .right),
                .wrap(body, x: 74, y: y + 32, w: W - 104, size: 15)]
        _ = app
        y += 120
    }
    return Shot(name: name, kind: "lock notification", widthPx: w, heightPx: h, dark: true, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

/// A bank text in Messages.
func smsShot(_ name: String, w: Int, h: Int, local: String, sender: String, bodies: [String], accept: [(String, String)],
             merchant: String?, note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("‹", x: 14, y: 70, size: 30), .box(x: W / 2 - 28, y: 58, w: 56, h: 56, shade: 0.7, radius: 28),
            .text(sender, x: W / 2, y: 120, size: 12, align: .center), .text("Text Message • SMS", x: W / 2, y: 160, size: 12, gray: true, align: .center)]
    var y: CGFloat = 190
    for body in bodies {
        let lines = CGFloat(body.count / 34 + 1)
        els += [.text("Today 10:32", x: W / 2, y: y, size: 12, gray: true, align: .center),
                .box(x: 14, y: y + 24, w: W * 0.72, h: lines * 22 + 20, shade: 0.88, radius: 18),
                .wrap(body, x: 28, y: y + 34, w: W * 0.72 - 28, size: 17)]
        y += lines * 22 + 70
    }
    return Shot(name: name, kind: "sms", widthPx: w, heightPx: h, dark: false, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

/// A receipt email in Mail.
func emailReceipt(_ name: String, w: Int, h: Int, local: String, from: String, subject: String, merchant: String,
                  items: [(String, String)], tail: [(String, String)], accept: [(String, String)], note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("‹ Inbox", x: 16, y: 60, size: 17), .text(from, x: 20, y: 104, size: 17, bold: true),
            .text("To: me", x: 20, y: 128, size: 14, gray: true), .text("Yesterday at 8:14 PM", x: W - 20, y: 104, size: 14, gray: true, align: .right),
            .text(subject, x: 20, y: 160, size: 20, bold: true),
            .text(merchant, x: W / 2, y: 220, size: 26, bold: true, align: .center),
            .text("Order #A8F3-2219", x: W / 2, y: 258, size: 14, gray: true, align: .center)]
    var y: CGFloat = 300
    for (l, v) in items { els += [.text(l, x: 28, y: y, size: 16), .text(v, x: W - 28, y: y, size: 16, align: .right)]; y += 32 }
    y += 14
    for (l, v) in tail {
        let bold = l.lowercased().hasPrefix("total")
        els += [.text(l, x: 28, y: y, size: bold ? 18 : 16, bold: bold), .text(v, x: W - 28, y: y, size: bold ? 18 : 16, bold: bold, align: .right)]
        y += 32
    }
    return Shot(name: name, kind: "email receipt", widthPx: w, heightPx: h, dark: false, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

/// A person-to-person payment app.
func p2pShot(_ name: String, w: Int, h: Int, local: String, headline: String, amount: String, sub: String, accept: [(String, String)],
             merchant: String?, note: String = "") -> Shot {
    let W = CGFloat(w) / 3
    var els = statusBar(W)
    els += [.text("✕", x: 20, y: 60, size: 20), .box(x: W / 2 - 44, y: 140, w: 88, h: 88, shade: 0.75, radius: 44),
            .text(headline, x: W / 2, y: 250, size: 22, bold: true, align: .center),
            .text(amount, x: W / 2, y: 300, size: 52, bold: true, align: .center),
            .text(sub, x: W / 2, y: 380, size: 15, gray: true, align: .center),
            .text("Dec 4, 2026 at 9:38 AM", x: W / 2, y: 410, size: 15, gray: true, align: .center),
            .text("Transaction ID 4091 8823 1170", x: W / 2, y: 440, size: 13, gray: true, align: .center)]
    return Shot(name: name, kind: "p2p", widthPx: w, heightPx: h, dark: false, local: local, els: els, accept: accept, merchant: merchant, note: note)
}

let A = (1179, 2556), B = (1290, 2796)

func allShots() -> [Shot] {
    var s: [Shot] = []
    // Wallet details, many currencies
    s.append(walletDetail("w01-usd-total", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Blue Bottle Coffee", place: "San Francisco, CA",
        amount: "$6.50", when: "Today, 9:38 AM", status: "Pending", card: "Apple Card", rows: [("Status", "Pending"), ("Total", "$6.50")], accept: [("6.50", "USD")]))
    s.append(walletDetail("w02-usd-nototal", w: B.0, h: B.1, dark: true, local: "USD", merchant: "Trader Joe's", place: "Oakland, CA",
        amount: "$84.17", when: "Yesterday, 6:12 PM", status: "Approved", card: "Chase Freedom ••••1234", rows: [("Card Number", "•••• 1234"), ("Daily Cash", "$1.68")], accept: [("84.17", "USD")]))
    s.append(walletDetail("w03-usd-large", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Delta Air Lines", place: "Atlanta, GA",
        amount: "$1,234.56", when: "Dec 2, 2026", status: "Completed", card: "Amex ••••1005", rows: [("Status", "Completed"), ("Amount", "$1,234.56")], accept: [("1234.56", "USD")]))
    s.append(walletDetail("w04-eur-de", w: A.0, h: A.1, dark: false, local: "EUR", merchant: "REWE", place: "Berlin",
        amount: "23,50 €", when: "Heute, 09:38", status: "Ausstehend", card: "N26 Mastercard", rows: [("Status", "Ausstehend"), ("Betrag", "23,50 €")], accept: [("23.50", "EUR")]))
    s.append(walletDetail("w05-eur-fr-grouping", w: B.0, h: B.1, dark: false, local: "EUR", merchant: "Fnac", place: "Paris",
        amount: "1\u{202F}234,56\u{00A0}€", when: "Aujourd’hui, 09:38", status: "En attente", card: "Visa ••••4421", rows: [("Statut", "En attente"), ("Montant", "1\u{202F}234,56\u{00A0}€")], accept: [("1234.56", "EUR")], note: "French grouping"))
    s.append(walletDetail("w06-gbp", w: A.0, h: A.1, dark: true, local: "GBP", merchant: "Pret A Manger", place: "London",
        amount: "£12.40", when: "Today, 08:02", status: "Pending", card: "Monzo ••••7781", rows: [("Status", "Pending")], accept: [("12.40", "GBP")]))
    s.append(walletDetail("w07-inr", w: A.0, h: A.1, dark: false, local: "INR", merchant: "Starbucks", place: "Bengaluru",
        amount: "₹1,250.00", when: "Today, 10:32 AM", status: "Completed", card: "HDFC Visa ••••4821", rows: [("Total", "₹1,250.00")], accept: [("1250.00", "INR")]))
    s.append(walletDetail("w08-jpy", w: B.0, h: B.1, dark: false, local: "JPY", merchant: "Ichiran Shibuya", place: "Tokyo",
        amount: "¥4,500", when: "Today, 12:10", status: "Approved", card: "Suica", rows: [("Total", "¥4,500")], accept: [("4500", "JPY")]))
    s.append(walletDetail("w09-chf", w: A.0, h: A.1, dark: false, local: "CHF", merchant: "Jelmoli", place: "Zürich",
        amount: "CHF 1’234.50", when: "Today, 15:40", status: "Pending", card: "UBS Visa", rows: [("Status", "Pending")], accept: [("1234.50", "CHF")], note: "Swiss grouping"))
    s.append(walletDetail("w10-sek", w: A.0, h: A.1, dark: false, local: "SEK", merchant: "ICA Maxi", place: "Stockholm",
        amount: "245,00 kr", when: "I dag 17:20", status: "Pending", card: "Swedbank Visa", rows: [("Status", "Pending")], accept: [("245.00", "SEK")]))
    s.append(walletDetail("w11-aud-local", w: B.0, h: B.1, dark: false, local: "AUD", merchant: "Woolworths Metro", place: "Sydney",
        amount: "$67.20", when: "Today, 6:45 pm", status: "Pending", card: "CommBank Debit", rows: [("Status", "Pending")], accept: [("67.20", "AUD")]))
    s.append(walletDetail("w12-brl-abroad", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Padaria Bella Paulista", place: "São Paulo",
        amount: "R$ 45,90", when: "Today, 8:15 AM", status: "Pending", card: "Wise Visa", rows: [("Status", "Pending")], accept: [("45.90", "BRL")], note: "R$ read as $"))
    s.append(walletDetail("w13-foreign-both", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Café de Flore", place: "Paris",
        amount: "$48.73", when: "Today, 1:05 PM", status: "Pending", card: "Apple Card", rows: [("Foreign Transaction", "€45.00"), ("Exchange Rate", "1.0829")], accept: [("48.73", "USD"), ("45.00", "EUR")]))
    s.append(walletDetail("w14-refund", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Uber", place: "Refund",
        amount: "+$20.00", when: "Today, 2:30 PM", status: "Refund", card: "Apple Card", rows: [("Status", "Completed"), ("Total", "+$20.00")], accept: [], note: "refund"))
    s.append(walletDetail("w15-krw", w: B.0, h: B.1, dark: false, local: "USD", merchant: "Olive Young", place: "Seoul",
        amount: "₩15,000", when: "Today, 4:12 PM", status: "Pending", card: "Wise Visa", rows: [("Status", "Pending")], accept: [("15000", "KRW")]))
    s.append(walletDetail("w16-sgd-abroad", w: A.0, h: A.1, dark: false, local: "INR", merchant: "Toast Box", place: "Singapore",
        amount: "S$12.80", when: "Today, 8:05 AM", status: "Pending", card: "Niyo Visa", rows: [("Status", "Pending")], accept: [("12.80", "SGD")], note: "S$ read as $"))
    // Wallet lists
    s.append(walletList("l01-applecard", w: A.0, h: A.1, dark: false, local: "USD", balance: "$1,482.35", available: "$8,517.65 Available",
        txns: [("Blue Bottle Coffee", "San Francisco, CA", "$6.50"), ("Trader Joe's", "Oakland, CA", "$84.17"), ("Uber", "Yesterday", "$23.45")], accept: [("6.50", "USD")]))
    s.append(walletList("l02-applecard-dark", w: B.0, h: B.1, dark: true, local: "USD", balance: "$312.09", available: "$4,687.91 Available",
        txns: [("Chipotle", "Today", "$14.85"), ("Shell", "Yesterday", "$52.37"), ("Netflix", "Tuesday", "$15.49"), ("Whole Foods", "Monday", "$67.89")], accept: [("14.85", "USD")]))
    s.append(walletList("l03-gbp", w: A.0, h: A.1, dark: false, local: "GBP", balance: "£1,402.18", available: "£3,597.82 Available",
        txns: [("Gail's Bakery", "Today", "£6.80"), ("TfL Travel Charge", "Yesterday", "£8.50")], accept: [("6.80", "GBP")]))
    // Bank app details
    s.append(bankDetail("b01-chase", w: A.0, h: A.1, local: "USD", bank: "Chase", merchant: "WHOLE FOODS MARKET", amount: "$67.89",
        balanceLabel: "Available balance", balance: "$3,210.55", rows: [("Date", "Dec 3, 2026"), ("Card", "•••• 1234"), ("Category", "Groceries")], accept: [("67.89", "USD")]))
    s.append(bankDetail("b02-credit", w: B.0, h: B.1, local: "USD", bank: "Capital One", merchant: "SHELL OIL 57444", amount: "$52.37",
        balanceLabel: "Available credit", balance: "$4,887.60", rows: [("Status", "Posted"), ("Reference", "4338 1234 5678")], accept: [("52.37", "USD")]))
    s.append(bankDetail("b03-hdfc", w: A.0, h: A.1, local: "INR", bank: "HDFC Bank", merchant: "SWIGGY", amount: "₹1,250.00",
        balanceLabel: "Available balance", balance: "₹23,456.78", rows: [("Mode", "UPI"), ("UPI Ref", "433812345678")], accept: [("1250.00", "INR")]))
    s.append(bankDetail("b04-paid-row", w: A.0, h: A.1, local: "GBP", bank: "Barclays", merchant: "TESCO STORES 2234", amount: "£45.99",
        balanceLabel: "Balance", balance: "£2,104.33", rows: [("Paid with", "Visa Debit ••1111"), ("Balance after", "£2,104.33")], accept: [("45.99", "GBP")]))
    s.append(bankDetail("b05-pending-auth", w: A.0, h: A.1, local: "USD", bank: "Discover", merchant: "CHEVRON 0091", amount: "$52.37",
        balanceLabel: "Current balance", balance: "$612.40", rows: [("Status", "Posted"), ("Original authorization", "$85.00")], accept: [("52.37", "USD")]))
    // Lock Screen notifications
    s.append(lockScreen("n01-chase", w: A.0, h: A.1, local: "USD", notes: [("CHASE", "Chase", "You made a $45.00 transaction with BLUE BOTTLE COFFEE on your card ending in 1234."),
        ("WALLET", "Wallet", "Apple Card: $23.45 at Uber.")], accept: [("45.00", "USD")], merchant: "Blue Bottle"))
    s.append(lockScreen("n02-monzo", w: B.0, h: B.1, local: "GBP", notes: [("MONZO", "Monzo", "You spent £12.40 at Pret A Manger 🥪"), ("MONZO", "Monzo", "Ben sent you £20")],
        accept: [("12.40", "GBP")], merchant: "Pret"))
    s.append(lockScreen("n03-wallet", w: A.0, h: A.1, local: "USD", notes: [("WALLET", "Trader Joe's", "$84.17 with Apple Card. Daily Cash $1.68.")],
        accept: [("84.17", "USD")], merchant: "Trader Joe"))
    s.append(lockScreen("n04-moneyin", w: A.0, h: A.1, local: "USD", notes: [("VENMO", "Venmo", "Alex Kim paid you $25.00 for pizza")],
        accept: [], merchant: nil, note: "money in"))
    // Bank texts in Messages
    s.append(smsShot("s01-hdfc", w: A.0, h: A.1, local: "INR", sender: "HDFCBK", bodies: [
        "Rs.1,250.00 debited from A/c XX4821 on 03-12-26 to VPA swiggy@icici (UPI Ref No 433812345678). Avl Bal Rs.23,456.78 -HDFC Bank"],
        accept: [("1250.00", "INR")], merchant: "swiggy"))
    s.append(smsShot("s02-icici", w: B.0, h: B.1, local: "INR", sender: "ICICIB", bodies: [
        "INR 2,500.00 spent on ICICI Bank Card XX9002 on 03-Dec-26 at AMAZON PAY IN. Avl Lmt: INR 1,23,456.00. To dispute, call 18001080"],
        accept: [("2500.00", "INR")], merchant: "Amazon"))
    s.append(smsShot("s03-boa", w: A.0, h: A.1, local: "USD", sender: "73981", bodies: [
        "Bank of America: Your debit card ending in 9910 was used for $23.17 at TRADER JOE'S #552 on 12/03."],
        accept: [("23.17", "USD")], merchant: "Trader Joe"))
    s.append(smsShot("s04-capone", w: A.0, h: A.1, local: "USD", sender: "227898", bodies: [
        "Capital One: A charge of $112.40 was made at SHELL OIL 57444 on your Venture card. Available credit: $4,887.60"],
        accept: [("112.40", "USD")], merchant: "Shell"))
    // Receipt emails
    s.append(emailReceipt("e01-ubereats", w: A.0, h: A.1, local: "USD", from: "Uber Receipts", subject: "Your Thursday evening order with Uber Eats", merchant: "Nopalito",
        items: [("2 × Tacos al pastor", "$15.00"), ("Guacamole", "$8.50"), ("Horchata", "$4.25")],
        tail: [("Subtotal", "$27.75"), ("Delivery Fee", "$2.99"), ("Service Fee", "$4.16"), ("Tip", "$5.00"), ("Total", "$39.90"), ("Visa ••••1234", "$39.90")], accept: [("39.90", "USD")]))
    s.append(emailReceipt("e02-savings", w: B.0, h: B.1, local: "USD", from: "DoorDash", subject: "Order Confirmation for Sam", merchant: "Chipotle",
        items: [("Burrito Bowl", "$12.85"), ("Chips & Queso", "$5.40")],
        tail: [("Subtotal", "$18.25"), ("Fees & Estimated Tax", "$3.15"), ("Dasher Tip", "$4.00"), ("Total", "$25.40"), ("Total savings", "$5.00")], accept: [("25.40", "USD")]))
    s.append(emailReceipt("e03-eur", w: A.0, h: A.1, local: "EUR", from: "Lieferando", subject: "Deine Bestellung bei Pizzeria Roma", merchant: "Pizzeria Roma",
        items: [("Pizza Margherita", "9,50 €"), ("Tiramisu", "5,90 €")],
        tail: [("Zwischensumme", "15,40 €"), ("Liefergebühr", "2,49 €"), ("Gesamt", "17,89 €")], accept: [("17.89", "EUR")]))
    s.append(emailReceipt("e04-amazon-total-before-tax", w: A.0, h: A.1, local: "USD", from: "Amazon.com", subject: "Your Amazon.com order has shipped", merchant: "Amazon.com",
        items: [("Anker USB-C Charger", "$35.99"), ("AmazonBasics Cable", "$9.49")],
        tail: [("Item Subtotal", "$45.48"), ("Total before tax", "$45.48"), ("Estimated tax", "$3.98"), ("Order Total", "$49.46")], accept: [("49.46", "USD")]))
    s.append(emailReceipt("e05-gift-card", w: A.0, h: A.1, local: "USD", from: "Target", subject: "Thanks for your order", merchant: "Target",
        items: [("Paper towels", "$18.99"), ("Coffee beans", "$12.49")],
        tail: [("Subtotal", "$31.48"), ("Tax", "$2.75"), ("Total", "$34.23"), ("Gift card", "-$20.00"), ("Amount charged", "$14.23")], accept: [("34.23", "USD"), ("14.23", "USD")]))
    // Person to person
    s.append(p2pShot("p01-paid", w: A.0, h: A.1, local: "USD", headline: "You paid Alex Kim", amount: "$25.00", sub: "for pizza", accept: [("25.00", "USD")], merchant: "Alex Kim"))
    s.append(p2pShot("p02-received", w: A.0, h: A.1, local: "USD", headline: "Alex Kim paid you", amount: "+$25.00", sub: "for pizza", accept: [], merchant: nil, note: "money in"))
    s.append(p2pShot("p03-upi", w: B.0, h: B.1, local: "INR", headline: "Paid to Rahul Sharma", amount: "₹350", sub: "UPI ID rahul@okhdfc", accept: [("350", "INR")], merchant: "Rahul Sharma"))
    return s
}

/// Written after the rules were tuned on `allShots`, and never tuned on.
func freshShots() -> [Shot] {
    var s: [Shot] = []
    s.append(walletDetail("x-w01-dailycash", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Tartine Bakery", place: "San Francisco, CA",
        amount: "$21.60", when: "Today, 8:40 AM", status: "Pending", card: "Apple Card", rows: [("Status", "Pending"), ("Daily Cash", "$0.43")], accept: [("21.60", "USD")]))
    s.append(walletDetail("x-w02-gbp-dark", w: B.0, h: B.1, dark: true, local: "GBP", merchant: "Dishoom", place: "London",
        amount: "£64.50", when: "Yesterday, 21:14", status: "Completed", card: "Amex ••••2008", rows: [("Status", "Completed"), ("Total", "£64.50")], accept: [("64.50", "GBP")]))
    s.append(walletDetail("x-w03-cad-abroad", w: A.0, h: A.1, dark: false, local: "USD", merchant: "Ramen Isshin", place: "Toronto",
        amount: "C$28.40", when: "Today, 7:02 PM", status: "Pending", card: "Wise Visa", rows: [("Status", "Pending")], accept: [("28.40", "CAD")]))
    s.append(walletList("x-l01-list", w: B.0, h: B.1, dark: false, local: "USD", balance: "$2,210.00", available: "$7,790.00 Available",
        txns: [("Philz Coffee", "Today", "$5.25"), ("Safeway", "Yesterday", "$43.10")], accept: [("5.25", "USD")]))
    s.append(bankDetail("x-b01-square", w: A.0, h: A.1, local: "USD", bank: "Wells Fargo", merchant: "SQ *SIGHTGLASS", amount: "$4.75",
        balanceLabel: "Available balance", balance: "$1,920.44", rows: [("Date", "Dec 3, 2026")], accept: [("4.75", "USD")]))
    s.append(bankDetail("x-b02-german", w: A.0, h: A.1, local: "EUR", bank: "N26", merchant: "Lidl", amount: "12,35 €",
        balanceLabel: "Kontostand", balance: "1.845,10 €", rows: [("Datum", "03.12.2026")], accept: [("12.35", "EUR")]))
    s.append(lockScreen("x-n01-debit-first", w: A.0, h: A.1, local: "USD", notes: [("AMEX", "Amex", "Card purchase: $56.20 at Nopa SF."),
        ("VENMO", "Venmo", "Chris paid you $20.00")], accept: [("56.20", "USD")], merchant: "Nopa"))
    s.append(lockScreen("x-n02-debit-second", w: B.0, h: B.1, local: "USD", notes: [("VENMO", "Venmo", "Chris paid you $20.00"),
        ("CHASE", "Chase", "You made a $31.00 transaction with LAZY BEAR on your card ending in 4410.")], accept: [("31.00", "USD")], merchant: "Lazy Bear"))
    s.append(smsShot("x-s01-axis", w: A.0, h: A.1, local: "INR", sender: "AXISBK", bodies: [
        "INR 780.00 debited from A/c no. XX3344 on 04-12-26 at ZOMATO. Avl Bal INR 15,210.40"], accept: [("780.00", "INR")], merchant: "Zomato"))
    s.append(emailReceipt("x-e01-instacart", w: A.0, h: A.1, local: "USD", from: "Instacart", subject: "Your order receipt", merchant: "Sprouts",
        items: [("Bananas", "$2.49"), ("Oat milk", "$5.99")], tail: [("Subtotal", "$8.48"), ("Service fee", "$2.00"), ("Total", "$10.48")], accept: [("10.48", "USD")]))
    s.append(p2pShot("x-p01-received", w: A.0, h: A.1, local: "USD", headline: "Sam paid you", amount: "+$40.00", sub: "for tickets", accept: [], merchant: nil, note: "money in"))
    return s
}

// MARK: - Scoring

func show(_ m: Money?) -> String {
    guard let m else { return "nothing" }
    let scale = Currency.minorUnitScale(for: m.currencyCode)
    let digits = Currency.minorUnitExponent(for: m.currencyCode)
    let major = m.minorUnits / scale, minor = m.minorUnits % scale
    let fraction = String(minor)
    return digits == 0 ? "\(m.currencyCode) \(major)" : "\(m.currencyCode) \(major).\(String(repeating: "0", count: max(0, digits - fraction.count)) + fraction)"
}

func key(_ s: String?) -> String { (s ?? "").lowercased().filter { $0.isLetter || $0.isNumber } }

func merchantOK(_ expected: String?, _ got: String?) -> Bool {
    guard let expected else { return true }
    let e = key(expected), g = key(got)
    guard !g.isEmpty else { return false }
    return g.contains(e) || e.contains(g) && g.count >= 3
}

struct Tally {
    var right = 0, wrongMoney = 0, falseCapture = 0, missed = 0, merchantRight = 0, merchantTotal = 0, count = 0

    mutating func add(want: [Money], got: Money?) -> String {
        count += 1
        if want.isEmpty {
            if got == nil { right += 1; return "ok" }
            falseCapture += 1; return "CAUGHT, SHOULD SKIP"
        }
        guard let got else { missed += 1; return "missed" }
        if want.contains(got) { right += 1; return "ok" }
        wrongMoney += 1; return "WRONG MONEY"
    }

    func summary(_ title: String) -> String {
        "\(title): \(count) cases. right \(right), wrong amount or currency \(wrongMoney), caught when it should skip \(falseCapture), "
            + "missed \(missed); merchant right \(merchantRight)/\(merchantTotal)"
    }
}

func runTexts(_ cases: [TextCase], title: String) -> Tally {
    var tally = Tally()
    for c in cases {
        let parsed = PaymentTextParser.parse(c.text, localCurrency: c.local)
        let want = money(c.amount, c.currency)
        let verdict = tally.add(want: want.map { [$0] } ?? [], got: parsed?.amount)
        var merchantGood = true
        if want != nil, parsed?.amount == want {
            tally.merchantTotal += 1
            merchantGood = merchantOK(c.merchant, parsed?.merchant)
            if merchantGood { tally.merchantRight += 1 }
        }
        if verdict != "ok" || !merchantGood {
            print("[\(verdict)\(merchantGood ? "" : ", merchant wrong")] \(c.note.isEmpty ? "" : "(\(c.note)) ")local \(c.local)")
            print("   \(c.text.replacingOccurrences(of: "\n", with: " / "))")
            print("   -> \(show(parsed?.amount)) \"\(parsed?.merchant ?? "nil")\"   right: \(show(want)) \(c.merchant ?? "")")
        }
    }
    print(tally.summary(title))
    return tally
}

let outFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CAPTURE_BENCH_OUT"] ?? NSTemporaryDirectory())

func load(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func visionLines(_ image: CGImage) async -> [String] {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    let observations = (try? await request.perform(on: image)) ?? []
    return observations.compactMap { $0.topCandidates(1).first?.string }
}

func runShots(_ shots: [Shot], title: String, verbose: Bool) async -> Tally {
    let folder = outFolder.appending(path: "shots")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var tally = Tally()
    for shot in shots {
        let url = folder.appending(path: shot.name + ".png")
        savePNG(render(shot), to: url)
        guard let image = load(url) else { continue }
        let reading = await ScreenshotPaymentReader.read(image, localCurrency: shot.local)
        let accept = shot.accept.compactMap { money($0.0, $0.1) }
        let verdict = tally.add(want: accept, got: reading.amount)
        let merchantGood = merchantOK(shot.merchant, reading.merchant)
        if !accept.isEmpty {
            tally.merchantTotal += 1
            if merchantGood { tally.merchantRight += 1 }
        }
        if verdict != "ok" || !merchantGood || verbose {
            print("[\(verdict)\(merchantGood ? "" : ", merchant wrong")] \(shot.name) (\(shot.kind), local \(shot.local)) \(shot.note)")
            let right = accept.map(show).joined(separator: " or ")
            print("   -> \(show(reading.amount)) \"\(reading.merchant ?? "nil")\"   right: \(right.isEmpty ? "nothing" : right) \(shot.merchant ?? "")")
            print("   vision: \(await visionLines(image).joined(separator: " | "))")
        }
    }
    print(tally.summary(title))
    return tally
}

struct PhotoAnswer: Decodable {
    var currency: String
    var total: String
    var pages: [String]?
}

func runPhotos(_ folder: URL) async {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    var tally = Tally()
    for json in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }) {
        guard let data = try? Data(contentsOf: json), let answer = try? JSONDecoder().decode(PhotoAnswer.self, from: data),
              answer.pages == nil else { continue }
        let base = json.deletingPathExtension()
        guard let url = ["jpg", "png"].map({ base.appendingPathExtension($0) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let image = load(url) else { continue }
        let reading = await ScreenshotPaymentReader.read(image, localCurrency: answer.currency)
        let want = money(answer.total, answer.currency)
        let verdict = tally.add(want: want.map { [$0] } ?? [], got: reading.amount)
        if verdict != "ok" { print("[\(verdict)] \(base.lastPathComponent): -> \(show(reading.amount)) right \(show(want))") }
    }
    print(tally.summary("PHOTOS"))
}

// MARK: - Repeats

struct Step {
    var merchant: String
    var amount: Money
    var at: TimeInterval
    var source: PendingPayment.Source
}

func runDupes() {
    let start = Date(timeIntervalSince1970: 1_796_380_000)
    func usd(_ s: String) -> Money { money(s, "USD")! }
    func text(_ body: String) -> (String, Money) {
        guard let parsed = PaymentTextParser.parse(body, localCurrency: "USD") else {
            print("NOT READ: \(body)")
            return ("?", Money(minorUnits: 1, currencyCode: "USD"))
        }
        return (parsed.merchant ?? "", parsed.amount)
    }
    var right = 0, total = 0, freshRight = 0, freshTotal = 0
    func scenario(_ title: String, expectOne: Bool, fresh: Bool = false, _ steps: [Step]) {
        var state = PaymentInboxState()
        for step in steps {
            let when = start.addingTimeInterval(step.at)
            state.capture(merchant: step.merchant, amount: step.amount, date: when, source: step.source, now: when)
        }
        let kept = state.payments.count, want = expectOne ? 1 : steps.count
        if fresh { freshTotal += 1; if kept == want { freshRight += 1 } } else { total += 1; if kept == want { right += 1 } }
        let list = state.payments.map { "\($0.merchant) \(show($0.amount))" }.joined(separator: "; ")
        print("\(kept == want ? "ok   " : "WRONG") \(fresh ? "[fresh] " : "")\(title): kept \(kept), right \(want)  [\(list)]")
    }
    let chase = text("Chase: You made a $6.50 transaction with BLUE BOTTLE COFFEE on your card ending in 1234.")
    scenario("Wallet 'Blue Bottle Coffee', then the Chase text 20 s later", expectOne: true,
             [Step(merchant: "Blue Bottle Coffee", amount: usd("6.50"), at: 0, source: .wallet), Step(merchant: chase.0, amount: chase.1, at: 20, source: .text)])
    scenario("Wallet 'Blue Bottle Coffee', then the Chase text named 'BLUE BOTTLE COFFEE'", expectOne: true,
             [Step(merchant: "Blue Bottle Coffee", amount: usd("6.50"), at: 0, source: .wallet), Step(merchant: "BLUE BOTTLE COFFEE", amount: chase.1, at: 20, source: .text)])
    let square = text("Card purchase: $5.75 at SQ *STARBUCKS 1234 on 12/03.")
    scenario("Wallet 'Starbucks', then a text from 'SQ *STARBUCKS 1234'", expectOne: true,
             [Step(merchant: "Starbucks", amount: usd("5.75"), at: 0, source: .wallet), Step(merchant: square.0, amount: square.1, at: 15, source: .text)])
    let uber = text("Wells Fargo card purchase: $23.45 at UBER *TRIP on 12/03/2026.")
    scenario("Wallet 'Uber', then a text from 'UBER *TRIP'", expectOne: true,
             [Step(merchant: "Uber", amount: usd("23.45"), at: 0, source: .wallet), Step(merchant: uber.0, amount: uber.1, at: 10, source: .text)])
    let hdfc = PaymentTextParser.parse("Rs.1,250.00 debited from A/c XX4821 on 03-12-26 to VPA swiggy@icici (UPI Ref No 4338). -HDFC", localCurrency: "INR")!
    scenario("Wallet 'Swiggy', then the HDFC text", expectOne: true,
             [Step(merchant: "Swiggy", amount: hdfc.amount, at: 0, source: .wallet), Step(merchant: hdfc.merchant ?? "", amount: hdfc.amount, at: 8, source: .text)])
    scenario("The Wallet automation runs twice, 5 s apart", expectOne: true,
             [Step(merchant: "Blue Bottle Coffee", amount: usd("6.50"), at: 0, source: .wallet), Step(merchant: "Blue Bottle Coffee", amount: usd("6.50"), at: 5, source: .wallet)])
    scenario("Wallet, then the bank text 3 min late", expectOne: true,
             [Step(merchant: "Trader Joe's", amount: usd("23.17"), at: 0, source: .wallet), Step(merchant: "TRADER JOE'S #552", amount: usd("23.17"), at: 180, source: .text)])
    scenario("Wallet 'Café de Flore', then a text 'CAFE DE FLORE'", expectOne: true,
             [Step(merchant: "Café de Flore", amount: usd("45.00"), at: 0, source: .wallet), Step(merchant: "CAFE DE FLORE", amount: usd("45.00"), at: 30, source: .text)])
    scenario("Two real $4.50 coffees, 60 s apart, both from Wallet", expectOne: false,
             [Step(merchant: "Blue Bottle Coffee", amount: usd("4.50"), at: 0, source: .wallet), Step(merchant: "Blue Bottle Coffee", amount: usd("4.50"), at: 60, source: .wallet)])
    scenario("Two unnamed $10 Wallet payments 90 s apart", expectOne: false,
             [Step(merchant: "", amount: usd("10.00"), at: 0, source: .wallet), Step(merchant: "", amount: usd("10.00"), at: 90, source: .wallet)])
    scenario("Two $12 rides from the same bank's texts, 3 min apart", expectOne: false, fresh: true,
             [Step(merchant: "Lyft", amount: usd("12.00"), at: 0, source: .text), Step(merchant: "Lyft", amount: usd("12.00"), at: 180, source: .text)])
    scenario("Wallet 'Sightglass Coffee', then a text from 'SQ *SIGHTGLASS COFFEE' 45 s later", expectOne: true, fresh: true,
             [Step(merchant: "Sightglass Coffee", amount: usd("4.50"), at: 0, source: .wallet), Step(merchant: "SQ *SIGHTGLASS COFFEE", amount: usd("4.50"), at: 45, source: .text)])
    scenario("Wallet 'Shake Shack', then the bank text 7 min late", expectOne: true, fresh: true,
             [Step(merchant: "Shake Shack", amount: usd("18.20"), at: 0, source: .wallet), Step(merchant: "SHAKE SHACK 0123", amount: usd("18.20"), at: 420, source: .text)])
    scenario("A bank text, then a screenshot of the same payment 30 s later", expectOne: true, fresh: true,
             [Step(merchant: "Pret A Manger", amount: usd("5.00"), at: 0, source: .text), Step(merchant: "PRET A MANGER", amount: usd("5.00"), at: 30, source: .screenshot)])
    scenario("$25 at Nobu in Wallet, then $25 at another place by text 40 min later", expectOne: false, fresh: true,
             [Step(merchant: "Nobu", amount: usd("25.00"), at: 0, source: .wallet), Step(merchant: "Sushi Zone", amount: usd("25.00"), at: 2_400, source: .text)])
    print("DUPES: right \(right)/\(total); fresh right \(freshRight)/\(freshTotal)")
}

// MARK: - Main

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "texts":
    _ = runTexts(textCases, title: "TEXTS")
    _ = runTexts(freshTextCases, title: "TEXTS, FRESH")
case "shots":
    _ = await runShots(allShots(), title: "SHOTS", verbose: arguments.contains("--show"))
    _ = await runShots(freshShots(), title: "SHOTS, FRESH", verbose: arguments.contains("--show"))
case "dupes":
    runDupes()
case "photos" where arguments.count > 2:
    await runPhotos(URL(fileURLWithPath: arguments[2]))
case "all":
    let texts = runTexts(textCases, title: "TEXTS"), freshTexts = runTexts(freshTextCases, title: "TEXTS, FRESH")
    let shots = await runShots(allShots(), title: "SHOTS", verbose: false)
    let freshShotTally = await runShots(freshShots(), title: "SHOTS, FRESH", verbose: false)
    runDupes()
    print("")
    for (title, tally) in [("TEXTS", texts), ("TEXTS, FRESH", freshTexts), ("SHOTS", shots), ("SHOTS, FRESH", freshShotTally)] {
        print(tally.summary(title))
    }
default:
    print(usage)
}
