// Scores how the app reads typed and spoken text: quick add notes, search questions and category titles.
// Built from the app's own sources by run.sh, and run on the Mac, which has the same on-device model as the
// phone. See Tools/TextBench/README.md.
import Foundation
import FoundationModels
import SpltCore

struct QACase {
    var text: String
    var locale: String
    var amount: String?          // expected major units as text ("60", "23.50"); nil = should stay blank
    var currency: String? = nil  // nil = locale default
    var people: [String]? = nil  // expected other people (full member names); nil = not stated (empty ok)
    var payer: String? = nil     // "me" or a member name; nil = not stated (me or nil ok)
    var split: String? = nil     // e.g. "exact:Sam Lee:20.00", "adj:Priya Shah:-10.00", "equal"
    var members: [String]? = nil // override group (others)
    var note: String = ""
}

let usMembers = ["Sam Lee", "Priya Shah", "Alex Kim", "José Ruiz", "Maya"]
let gbMembers = ["Ollie", "Charlotte", "Harry", "Amelia"]
let inMembers = ["Rahul", "Priya", "Aditya", "Neha"]
let deMembers = ["Lukas", "Anna", "Jonas", "Lea", "Jürgen"]
let frMembers = ["Camille", "Louis", "Chloé", "Hugo"]
let jpMembers = ["Yuki", "Haruto", "Sakura", "Ren"]

func defaultMembers(_ locale: String) -> [String] {
    switch locale {
    case "en_GB": gbMembers
    case "en_IN": inMembers
    case "de_DE": deMembers
    case "fr_FR": frMembers
    case "ja_JP": jpMembers
    default: usMembers
    }
}

func currencyFor(_ locale: String) -> String {
    switch locale {
    case "en_GB": "GBP"
    case "en_IN": "INR"
    case "de_DE", "fr_FR": "EUR"
    case "ja_JP": "JPY"
    default: "USD"
    }
}

let qaCases: [QACase] = [
    // en_US typed
    QACase(text: "dinner 60 with Sam and Priya", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"]),
    QACase(text: "Dinner $60 with Sam and Priya, I paid", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], payer: "me"),
    QACase(text: "uber 23.50 w/ alex", locale: "en_US", amount: "23.50", people: ["Alex Kim"]),
    QACase(text: "groceries 84.20 paid by Priya", locale: "en_US", amount: "84.20", people: ["Priya Shah"], payer: "Priya Shah"),
    QACase(text: "Sam paid 120 for the hotel", locale: "en_US", amount: "120", people: ["Sam Lee"], payer: "Sam Lee"),
    QACase(text: "lunch sixty bucks with maya", locale: "en_US", amount: "60", people: ["Maya"]),
    QACase(text: "coffee twenty five dollars with Sam", locale: "en_US", amount: "25", people: ["Sam Lee"]),
    QACase(text: "pizza 1,250.00 with Sam", locale: "en_US", amount: "1250", people: ["Sam Lee"]),
    QACase(text: "rent 2k with Priya", locale: "en_US", amount: "2000", people: ["Priya Shah"]),
    QACase(text: "concert tickets 1.5k with alex and sam", locale: "en_US", amount: "1500", people: ["Alex Kim", "Sam Lee"]),
    QACase(text: "dinner at 7pm 85 with Sam", locale: "en_US", amount: "85", people: ["Sam Lee"]),
    QACase(text: "dinner for 3 people 90", locale: "en_US", amount: "90"),
    QACase(text: "brunch on the 3rd 45 with maya", locale: "en_US", amount: "45", people: ["Maya"]),
    QACase(text: "drinks 40 plus 20% tip with Sam", locale: "en_US", amount: "48", people: ["Sam Lee"], note: "tip percent"),
    QACase(text: "dinner 60 + 15 tip with Priya", locale: "en_US", amount: "75", people: ["Priya Shah"], note: "tip added"),
    QACase(text: "6 coffees at 3.50 each", locale: "en_US", amount: "21", note: "count x unit price"),
    QACase(text: "coffees 3.50 x 6", locale: "en_US", amount: "21", note: "count x unit price"),
    QACase(text: "Sam owes me 20 for tickets", locale: "en_US", amount: "20", people: ["Sam Lee"], payer: "me", split: "exact:Sam Lee:20.00", note: "owes me"),
    QACase(text: "I owe Sam 15 for lunch", locale: "en_US", amount: "15", people: ["Sam Lee"], payer: "Sam Lee", note: "I owe X"),
    QACase(text: "Sam paid 45 for my lunch", locale: "en_US", amount: "45", people: ["Sam Lee"], payer: "Sam Lee", split: "exact:Sam Lee:0.00", note: "for my lunch: Sam's share is 0, so the writer's is the 45"),
    QACase(text: "dinner 20 each with Sam and Priya", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"]),
    QACase(text: "dinner 20 each", locale: "en_US", amount: nil, note: "per person, head count unknown"),
    QACase(text: "bought 2 pounds of beef for 15 with Sam", locale: "en_US", amount: "15", people: ["Sam Lee"], note: "pounds weight"),
    QACase(text: "1 lb coffee beans 18", locale: "en_US", amount: "18"),
    QACase(text: "flight 450 on Dec 3 with Sam", locale: "en_US", amount: "450", people: ["Sam Lee"]),
    QACase(text: "dinner yesterday 60 with sam", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "60 for dinner with Sam", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "paid 75 for gas", locale: "en_US", amount: "75", payer: "me"),
    QACase(text: "Alex covered the cab 32", locale: "en_US", amount: "32", people: ["Alex Kim"], payer: "Alex Kim"),
    QACase(text: "split 90 evenly with Sam, Priya and Alex", locale: "en_US", amount: "90", people: ["Sam Lee", "Priya Shah", "Alex Kim"], split: "equal"),
    QACase(text: "movie 36 with Sam & Priya, Priya owes 10 less", locale: "en_US", amount: "36", people: ["Sam Lee", "Priya Shah"], split: "adj:Priya Shah:-10.00"),
    QACase(text: "groceries 80, Priya owes 25", locale: "en_US", amount: "80", people: ["Priya Shah"], split: "exact:Priya Shah:25.00"),
    QACase(text: "dinner with sam 60", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "dinner with jose 40", locale: "en_US", amount: "40", people: ["José Ruiz"]),
    QACase(text: "dinner with Sammy 40", locale: "en_US", amount: "40", people: ["Sam Lee"], note: "nickname"),
    QACase(text: "hotel 300 between Sam, Priya, Alex and me", locale: "en_US", amount: "300", people: ["Sam Lee", "Priya Shah", "Alex Kim"]),
    QACase(text: "Lunch 48 with Maya and Sam Lee", locale: "en_US", amount: "48", people: ["Maya", "Sam Lee"]),
    QACase(text: "Uber to terminal 2 for 35", locale: "en_US", amount: "35"),
    QACase(text: "table 12 dinner 140", locale: "en_US", amount: "140"),
    QACase(text: "room 304 for 2 nights 380", locale: "en_US", amount: "380"),
    QACase(text: "5k run registration 40 with Sam", locale: "en_US", amount: "40", people: ["Sam Lee"]),
    QACase(text: "Netflix 15.49 with Priya", locale: "en_US", amount: "15.49", people: ["Priya Shah"]),
    QACase(text: "Bday gift for Maya 50 with Sam and Alex", locale: "en_US", amount: "50", people: ["Sam Lee", "Alex Kim"]),
    QACase(text: "1,5k for the cabin with Sam", locale: "en_US", amount: "1500", people: ["Sam Lee"]),
    QACase(text: "€45 dinner with Sam", locale: "en_US", amount: "45", currency: "EUR", people: ["Sam Lee"]),
    QACase(text: "dinner 45 euros with Sam", locale: "en_US", amount: "45", currency: "EUR", people: ["Sam Lee"]),
    QACase(text: "twelve fifty for coffee with Sam", locale: "en_US", amount: "12.50", people: ["Sam Lee"], note: "spoken price"),
    QACase(text: "one fifty for groceries with Priya", locale: "en_US", amount: "1.50", people: ["Priya Shah"], note: "spoken price, read like twelve fifty"),
    QACase(text: "a hundred and twenty for dinner with Sam", locale: "en_US", amount: "120", people: ["Sam Lee"]),
    QACase(text: "two hundred dollars hotel with alex", locale: "en_US", amount: "200", people: ["Alex Kim"]),
    QACase(text: "dinner 60 with Sam at 8:30", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "dinner 60 with Sam and Priya on March 15", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"]),
    QACase(text: "2 pizzas 30 with Alex", locale: "en_US", amount: "30", people: ["Alex Kim"]),
    QACase(text: "parking 12 for 3 hours", locale: "en_US", amount: "12"),
    QACase(text: "Sam and Priya owe 20 each for the tickets", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], payer: "me", note: "owe each"),
    QACase(text: "I paid 60 for Sam's dinner", locale: "en_US", amount: "60", people: ["Sam Lee"], payer: "me", split: "exact:Sam Lee:60.00", note: "for X's"),
    QACase(text: "dinner 60 with Sam, he paid", locale: "en_US", amount: "60", people: ["Sam Lee"], payer: "Sam Lee"),
    QACase(text: "Priya got the check, 95 for dinner with Sam", locale: "en_US", amount: "95", people: ["Priya Shah", "Sam Lee"], payer: "Priya Shah"),
    // en_US dictation style
    QACase(text: "dinner sixty dollars with sam and priya i paid", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], payer: "me"),
    QACase(text: "uber twenty three fifty with alex", locale: "en_US", amount: "23.50", people: ["Alex Kim"], note: "spoken price"),
    QACase(text: "groceries eighty four twenty paid by priya", locale: "en_US", amount: "84.20", people: ["Priya Shah"], payer: "Priya Shah", note: "spoken price"),
    QACase(text: "coffee five bucks with maya", locale: "en_US", amount: "5", people: ["Maya"]),
    QACase(text: "lunch forty five with sam lee and alex", locale: "en_US", amount: "45", people: ["Sam Lee", "Alex Kim"]),
    QACase(text: "movie tickets thirty six with priya she paid", locale: "en_US", amount: "36", people: ["Priya Shah"], payer: "Priya Shah"),
    QACase(text: "Dinner $60 with Sam and Priya. Sam paid.", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], payer: "Sam Lee"),
    QACase(text: "Lunch with Sam 23", locale: "en_US", amount: "23", people: ["Sam Lee"]),
    QACase(text: "gas $45.67 w/ Sam & Alex", locale: "en_US", amount: "45.67", people: ["Sam Lee", "Alex Kim"]),
    QACase(text: "Costco run 212.38 with Priya, she paid", locale: "en_US", amount: "212.38", people: ["Priya Shah"], payer: "Priya Shah"),
    QACase(text: "trip deposit $1,000 with Sam, Priya, Alex and Maya", locale: "en_US", amount: "1000", people: ["Sam Lee", "Priya Shah", "Alex Kim", "Maya"]),
    QACase(text: "breakfast 18 with Sam on 4/12", locale: "en_US", amount: "18", people: ["Sam Lee"]),
    QACase(text: "bowling 2 games 48 with Alex", locale: "en_US", amount: "48", people: ["Alex Kim"]),
    QACase(text: "uber 18 at 2am with maya", locale: "en_US", amount: "18", people: ["Maya"]),
    QACase(text: "dinner 60.5 with sam", locale: "en_US", amount: "60.50", people: ["Sam Lee"]),
    QACase(text: "dinner 60,50 with sam", locale: "en_US", amount: "60.50", people: ["Sam Lee"]),
    QACase(text: "dinner 1.234,56 with Sam", locale: "en_US", amount: "1234.56", people: ["Sam Lee"]),
    QACase(text: "dinner 1 234.56 with Sam", locale: "en_US", amount: "1234.56", people: ["Sam Lee"]),
    QACase(text: "120 for 4 of us at the bar", locale: "en_US", amount: "120"),
    QACase(text: "Sam's birthday dinner 200 with Priya and Alex", locale: "en_US", amount: "200", people: ["Priya Shah", "Alex Kim"]),
    QACase(text: "dinner 60 with Sam but not Priya", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "dinner 60 with priya and sam lee", locale: "en_US", amount: "60", people: ["Priya Shah", "Sam Lee"]),
    QACase(text: "movie 30 with Sam, Priya owes 5 more", locale: "en_US", amount: "30", people: ["Sam Lee", "Priya Shah"], split: "adj:Priya Shah:5.00"),
    QACase(text: "groceries 64 w Priya", locale: "en_US", amount: "64", people: ["Priya Shah"]),
    QACase(text: "dinner 90 with Sam and Priya, Sam owes 40", locale: "en_US", amount: "90", people: ["Sam Lee", "Priya Shah"], split: "exact:Sam Lee:40.00"),
    QACase(text: "dinner 60 with Sam, Priya paid", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], payer: "Priya Shah"),
    QACase(text: "Alex treated us to lunch 54 with Maya", locale: "en_US", amount: "54", people: ["Alex Kim", "Maya"], payer: "Alex Kim"),
    QACase(text: "tip 10 on 50 dinner with Sam", locale: "en_US", amount: "60", people: ["Sam Lee"], note: "tip on"),
    QACase(text: "dinner 60 with Sam and Priya, Sam left early so he owes 10 less", locale: "en_US", amount: "60", people: ["Sam Lee", "Priya Shah"], split: "adj:Sam Lee:-10.00"),
    QACase(text: "4 tickets 25 each with Sam, Priya and Alex", locale: "en_US", amount: "100", people: ["Sam Lee", "Priya Shah", "Alex Kim"]),
    QACase(text: "hotel 2 nights 150 a night with Sam", locale: "en_US", amount: "300", people: ["Sam Lee"], note: "per night"),
    QACase(text: "Electric bill 112.40 for November with Priya", locale: "en_US", amount: "112.40", people: ["Priya Shah"]),
    QACase(text: "dinner 60 with Sam, Sam paid 40 and I paid 20", locale: "en_US", amount: "60", people: ["Sam Lee"], note: "multi payer"),
    // ambiguity: two Sams
    QACase(text: "dinner 60 with Sam", locale: "en_US", amount: "60", people: ["?Sam"], members: ["Sam Lee", "Sam Patel", "Priya"], note: "two Sams"),
    QACase(text: "dinner 60 with sam", locale: "en_US", amount: "60", people: ["?Sam"], members: ["Sam Lee", "Sam Patel", "Priya"], note: "two Sams lowercase"),
    QACase(text: "Sam paid 60 for dinner", locale: "en_US", amount: "60", people: ["?Sam"], payer: "?Sam", members: ["Sam Lee", "Sam Patel", "Priya"], note: "two Sams payer"),
    QACase(text: "dinner 60 with Sam Patel", locale: "en_US", amount: "60", people: ["Sam Patel"], members: ["Sam Lee", "Sam Patel", "Priya"]),
    QACase(text: "dinner 60 with sam patel", locale: "en_US", amount: "60", people: ["Sam Patel"], members: ["Sam Lee", "Sam Patel", "Priya"]),
    QACase(text: "dinner 60 with sam and priya", locale: "en_US", amount: "60", people: ["?Sam", "Priya"], members: ["Sam Lee", "Sam Patel", "Priya"], note: "two Sams lowercase"),
    // similar names
    QACase(text: "lunch 30 with Ana", locale: "en_US", amount: "30", people: ["Ana"], members: ["Ana", "Anna", "Dan", "Daniel"]),
    QACase(text: "lunch 30 with Anna", locale: "en_US", amount: "30", people: ["Anna"], members: ["Ana", "Anna", "Dan", "Daniel"]),
    QACase(text: "lunch 30 with Dan", locale: "en_US", amount: "30", people: ["Dan"], members: ["Ana", "Anna", "Dan", "Daniel"]),
    QACase(text: "lunch 30 with Danny", locale: "en_US", amount: "30", people: ["?Danny"], members: ["Ana", "Anna", "Dan", "Daniel"]),
    QACase(text: "lunch 30 with dan and ana", locale: "en_US", amount: "30", people: ["Dan", "Ana"], members: ["Ana", "Anna", "Dan", "Daniel"]),
    // en_GB
    QACase(text: "dinner £60 with Ollie and Charlotte", locale: "en_GB", amount: "60", people: ["Ollie", "Charlotte"]),
    QACase(text: "pub 32.40 with harry", locale: "en_GB", amount: "32.40", people: ["Harry"]),
    QACase(text: "taxi 15 quid with Amelia", locale: "en_GB", amount: "15", people: ["Amelia"]),
    QACase(text: "train tickets 1,234.50 with Ollie", locale: "en_GB", amount: "1234.50", people: ["Ollie"]),
    QACase(text: "takeaway 25 pounds with Harry", locale: "en_GB", amount: "25", people: ["Harry"]),
    QACase(text: "coffee 3 pounds 50 with Ollie", locale: "en_GB", amount: "3.50", people: ["Ollie"]),
    QACase(text: "coffee £3.50 with Charlotte", locale: "en_GB", amount: "3.50", people: ["Charlotte"]),
    QACase(text: "dinner 45 on the 3rd of March with Amelia", locale: "en_GB", amount: "45", people: ["Amelia"]),
    QACase(text: "Charlotte paid £120 for the cottage", locale: "en_GB", amount: "120", people: ["Charlotte"], payer: "Charlotte"),
    QACase(text: "milk 80p with Ollie", locale: "en_GB", amount: "0.80", people: ["Ollie"]),
    QACase(text: "dinner 60 plus 10% service with Harry", locale: "en_GB", amount: "66", people: ["Harry"], note: "service percent"),
    QACase(text: "fiver for coffee with Ollie", locale: "en_GB", amount: "5", people: ["Ollie"]),
    QACase(text: "tenner for the taxi with Amelia", locale: "en_GB", amount: "10", people: ["Amelia"]),
    QACase(text: "dinner 60 between me, Ollie and Charlotte, I paid", locale: "en_GB", amount: "60", people: ["Ollie", "Charlotte"], payer: "me"),
    QACase(text: "flat deposit 1.2k with Harry", locale: "en_GB", amount: "1200", people: ["Harry"]),
    QACase(text: "Ollie owes me 20 for tickets", locale: "en_GB", amount: "20", people: ["Ollie"], payer: "me", split: "exact:Ollie:20.00", note: "owes me"),
    QACase(text: "dinner on 12/03 for 48 with Harry", locale: "en_GB", amount: "48", people: ["Harry"]),
    QACase(text: "Harry paid 2 pounds 40 for parking", locale: "en_GB", amount: "2.40", people: ["Harry"], payer: "Harry"),
    // en_IN
    QACase(text: "dinner ₹1,500 with Rahul and Priya", locale: "en_IN", amount: "1500", people: ["Rahul", "Priya"]),
    QACase(text: "cab 450 rs with Aditya", locale: "en_IN", amount: "450", people: ["Aditya"]),
    QACase(text: "rent 25,000 with Neha", locale: "en_IN", amount: "25000", people: ["Neha"]),
    QACase(text: "trip 1,50,000 with Rahul, Priya", locale: "en_IN", amount: "150000", people: ["Rahul", "Priya"]),
    QACase(text: "groceries Rs. 2,340 with Neha", locale: "en_IN", amount: "2340", people: ["Neha"]),
    QACase(text: "chai 40 rupees with Rahul", locale: "en_IN", amount: "40", people: ["Rahul"]),
    QACase(text: "hotel 1.5 lakh with Aditya", locale: "en_IN", amount: "150000", people: ["Aditya"], note: "lakh"),
    QACase(text: "hotel 2 lakh with Aditya and Neha", locale: "en_IN", amount: "200000", people: ["Aditya", "Neha"], note: "lakh"),
    QACase(text: "wedding gift 5k with Priya and Neha", locale: "en_IN", amount: "5000", people: ["Priya", "Neha"]),
    QACase(text: "flight 12k with rahul", locale: "en_IN", amount: "12000", people: ["Rahul"]),
    QACase(text: "movie 600 with Neha, Rahul paid", locale: "en_IN", amount: "600", people: ["Neha", "Rahul"], payer: "Rahul"),
    QACase(text: "Zomato 845.50 with aditya", locale: "en_IN", amount: "845.50", people: ["Aditya"]),
    QACase(text: "Swiggy order 1,234 paid by priya", locale: "en_IN", amount: "1234", people: ["Priya"], payer: "Priya"),
    QACase(text: "petrol 3000 for 2 days trip with Rahul", locale: "en_IN", amount: "3000", people: ["Rahul"]),
    QACase(text: "auto fifty rupees with Neha", locale: "en_IN", amount: "50", people: ["Neha"]),
    QACase(text: "dinner 2.5k with Aditya and Neha", locale: "en_IN", amount: "2500", people: ["Aditya", "Neha"]),
    QACase(text: "Uber 340 with Priya at 11pm", locale: "en_IN", amount: "340", people: ["Priya"]),
    QACase(text: "Rahul owes me 500 for the tickets", locale: "en_IN", amount: "500", people: ["Rahul"], payer: "me", split: "exact:Rahul:500.00", note: "owes me"),
    QACase(text: "dinner 1200 for 4 people with Rahul", locale: "en_IN", amount: "1200", people: ["Rahul"]),
    // de_DE
    QACase(text: "Abendessen 60 mit Lukas und Anna", locale: "de_DE", amount: "60", people: ["Lukas", "Anna"], note: "German joiners"),
    QACase(text: "Pizza 23,50 € mit Jonas", locale: "de_DE", amount: "23.50", people: ["Jonas"]),
    QACase(text: "Miete 1.200 mit Lea", locale: "de_DE", amount: "1200", people: ["Lea"]),
    QACase(text: "Hotel 1.234,56 mit Anna", locale: "de_DE", amount: "1234.56", people: ["Anna"]),
    QACase(text: "Tanken 45,90 mit juergen", locale: "de_DE", amount: "45.90", people: ["Jürgen"]),
    QACase(text: "Kino 24 mit Lea, ich habe bezahlt", locale: "de_DE", amount: "24", people: ["Lea"], payer: "me"),
    QACase(text: "Lukas hat 80 für das Essen bezahlt", locale: "de_DE", amount: "80", people: ["Lukas"], payer: "Lukas"),
    QACase(text: "Bier 12,5 mit Jonas", locale: "de_DE", amount: "12.50", people: ["Jonas"]),
    QACase(text: "Essen um 19 Uhr 75 mit Anna", locale: "de_DE", amount: "75", people: ["Anna"]),
    QACase(text: "Taxi 30 Euro mit Lea", locale: "de_DE", amount: "30", people: ["Lea"]),
    QACase(text: "Dinner 60 with Lukas", locale: "de_DE", amount: "60", people: ["Lukas"]),
    QACase(text: "Urlaub 2.500 € mit Anna und Lukas", locale: "de_DE", amount: "2500", people: ["Anna", "Lukas"]),
    QACase(text: "Einkauf 87,40 mit Lea am 3. März", locale: "de_DE", amount: "87.40", people: ["Lea"]),
    QACase(text: "Frühstück 18,90 € mit Jürgen", locale: "de_DE", amount: "18.90", people: ["Jürgen"]),
    QACase(text: "Bahn 1.234 mit Lukas", locale: "de_DE", amount: "1234", people: ["Lukas"]),
    QACase(text: "Essen für 4 Personen 120 mit Anna", locale: "de_DE", amount: "120", people: ["Anna"]),
    QACase(text: "Abendessen sechzig Euro mit Anna", locale: "de_DE", amount: "60", people: ["Anna"], note: "German number word"),
    QACase(text: "Lea schuldet mir 20 für Kino", locale: "de_DE", amount: "20", people: ["Lea"], payer: "me", note: "owes me (German)"),
    QACase(text: "Getränke 40 mit Jonas, Jonas hat bezahlt", locale: "de_DE", amount: "40", people: ["Jonas"], payer: "Jonas"),
    // fr_FR
    QACase(text: "dîner 60 avec Camille et Louis", locale: "fr_FR", amount: "60", people: ["Camille", "Louis"], note: "French joiners"),
    QACase(text: "taxi 23,50 € avec Hugo", locale: "fr_FR", amount: "23.50", people: ["Hugo"]),
    QACase(text: "loyer 1 200 avec Chloé", locale: "fr_FR", amount: "1200", people: ["Chloé"], note: "space thousands"),
    QACase(text: "loyer 1\u{202F}200 € avec Chloé", locale: "fr_FR", amount: "1200", people: ["Chloé"], note: "narrow nbsp thousands"),
    QACase(text: "courses 1 234,56 € avec Louis", locale: "fr_FR", amount: "1234.56", people: ["Louis"]),
    QACase(text: "resto 45 € avec chloe", locale: "fr_FR", amount: "45", people: ["Chloé"]),
    QACase(text: "Hugo a payé 80 pour le dîner", locale: "fr_FR", amount: "80", people: ["Hugo"], payer: "Hugo"),
    QACase(text: "ciné 24 avec Camille, j'ai payé", locale: "fr_FR", amount: "24", people: ["Camille"], payer: "me"),
    QACase(text: "vacances 2 500 € avec Louis et Hugo", locale: "fr_FR", amount: "2500", people: ["Louis", "Hugo"], note: "space thousands"),
    QACase(text: "apéro 32,40 avec Hugo", locale: "fr_FR", amount: "32.40", people: ["Hugo"]),
    QACase(text: "dîner 60 € à 20h avec Camille", locale: "fr_FR", amount: "60", people: ["Camille"]),
    QACase(text: "essence 70 euros avec Chloé", locale: "fr_FR", amount: "70", people: ["Chloé"]),
    QACase(text: "dinner 60 with Camille", locale: "fr_FR", amount: "60", people: ["Camille"]),
    QACase(text: "hôtel 3 nuits 450 avec Louis", locale: "fr_FR", amount: "450", people: ["Louis"]),
    QACase(text: "billets 2 400 € avec Camille", locale: "fr_FR", amount: "2400", people: ["Camille"], note: "space thousands"),
    // ja_JP
    QACase(text: "ラーメン 1200円 with Yuki", locale: "ja_JP", amount: "1200", people: ["Yuki"]),
    QACase(text: "dinner ¥4,500 with Haruto and Sakura", locale: "ja_JP", amount: "4500", people: ["Haruto", "Sakura"]),
    QACase(text: "taxi 3500 yen with Ren", locale: "ja_JP", amount: "3500", people: ["Ren"]),
    QACase(text: "hotel 2.5万 with Yuki", locale: "ja_JP", amount: "25000", people: ["Yuki"], note: "man unit"),
    QACase(text: "hotel 3万円 with Yuki", locale: "ja_JP", amount: "30000", people: ["Yuki"], note: "man unit"),
    QACase(text: "karaoke 6000 with Ren and Yuki, Ren paid", locale: "ja_JP", amount: "6000", people: ["Ren", "Yuki"], payer: "Ren"),
    QACase(text: "lunch 1,200 with Sakura", locale: "ja_JP", amount: "1200", people: ["Sakura"]),
    QACase(text: "drinks 8000 for 4 people with Haruto", locale: "ja_JP", amount: "8000", people: ["Haruto"]),
    QACase(text: "コーヒー 450円", locale: "ja_JP", amount: "450"),
    QACase(text: "dinner $40 with Yuki", locale: "ja_JP", amount: "40", currency: "USD", people: ["Yuki"]),
    QACase(text: "ramen 1.200 with Haruto", locale: "ja_JP", amount: "1200", people: ["Haruto"]),
    QACase(text: "居酒屋 12,000円 ゆきと", locale: "ja_JP", amount: "12000"),
    QACase(text: "dinner 5000 at 7pm with Sakura", locale: "ja_JP", amount: "5000", people: ["Sakura"]),
    QACase(text: "￥3,000 lunch with Ren", locale: "ja_JP", amount: "3000", people: ["Ren"], note: "fullwidth yen"),
    QACase(text: "lunch ３０００ with Ren", locale: "ja_JP", amount: "3000", people: ["Ren"], note: "fullwidth digits"),
    // signs, codes and years that used to change the amount
    QACase(text: "Dinner HK$200 with Sam", locale: "en_US", amount: "200", currency: "HKD", people: ["Sam Lee"]),
    QACase(text: "lunch US$40 with Priya", locale: "en_US", amount: "40", currency: "USD", people: ["Priya Shah"]),
    QACase(text: "Dinner $45 CAD with Sam", locale: "en_US", amount: "45", currency: "CAD", people: ["Sam Lee"]),
    QACase(text: "Dinner 60 on Dec 3 2024 with Sam", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "Dinner 60 on Dec 3, 2025 with Sam", locale: "en_US", amount: "60", people: ["Sam Lee"]),
    QACase(text: "rent 900 for December 2024 with Maya", locale: "en_US", amount: "900", people: ["Maya"]),
    QACase(text: "beer ₪45 with Maya", locale: "en_US", amount: "45", currency: "ILS", people: ["Maya"]),
    QACase(text: "beer ₿45 with Maya", locale: "en_US", amount: nil, people: ["Maya"]),
    QACase(text: "ramen ￥1200 with Maya", locale: "en_US", amount: "1200", currency: "JPY", people: ["Maya"]),
    QACase(text: "dinner 100 RMB with Maya", locale: "en_US", amount: "100", currency: "CNY", people: ["Maya"]),
    QACase(text: "Hotel 1234.500 KWD with Sam", locale: "en_US", amount: "1234.500", currency: "KWD", people: ["Sam Lee"]),
    QACase(text: "taxi Rs 2 500 with Alex", locale: "en_US", amount: "2500", currency: "INR", people: ["Alex Kim"], note: "spaced thousands"),
    QACase(text: "hotel USD 1 200 with Maya", locale: "en_US", amount: "1200", people: ["Maya"], note: "spaced thousands"),
    QACase(text: "flat Rs 1 25 000 with Neha", locale: "en_IN", amount: "125000", people: ["Neha"], note: "spaced lakh"),
    QACase(text: "I paid 2 500 for the hotel with Maya", locale: "en_US", amount: "2500", people: ["Maya"], payer: "me", note: "spaced thousands"),
    QACase(text: "hotel Dec 3 249 € with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "a day and a price, or 3 249"),
    QACase(text: "tickets 2 500 with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "one number or two"),
    QACase(text: "dinner at 8 120.50 with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "one number or two"),
    QACase(text: "hotel Dec 3 2025 USD 45 with Alex", locale: "en_US", amount: "45", people: ["Alex Kim"], note: "a year is no price"),
    QACase(text: "hotel 3 Dec 1 200 € with Harry", locale: "en_GB", amount: "1200", currency: "EUR", people: ["Harry"], note: "a day, then a price with thousands"),
    QACase(text: "flights 15 Nov 12 500 kr with Alex", locale: "en_US", amount: "12500", currency: "SEK", people: ["Alex Kim"], note: "a day, then a price with thousands"),
    QACase(text: "ski trip Dec 45 000 yen with Maya", locale: "en_US", amount: "45000", currency: "JPY", people: ["Maya"], note: "45 is no day"),
    QACase(text: "room 12 000 yen with Maya", locale: "en_US", amount: "12000", currency: "JPY", people: ["Maya"], note: "000 is no price"),
    QACase(text: "hotel Dec 3, 249 € with Maya", locale: "en_US", amount: "249", currency: "EUR", people: ["Maya"], note: "a day, then a price"),
    QACase(text: "loyer Dec 1 200 € avec Hugo", locale: "fr_FR", amount: nil, people: ["Hugo"], note: "a day and a price, or 1 200"),
    QACase(text: "room 1 200 euros with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "a room and a price, or 1 200"),
    QACase(text: "hotel on March 15, 2025 CAD $45 with Alex", locale: "en_US", amount: "45", currency: "CAD", people: ["Alex Kim"], note: "a year is no price"),
    QACase(text: "rent 900 for Dec. 2024 with Priya", locale: "en_US", amount: "900", people: ["Priya Shah"], note: "a year is no price"),
    QACase(text: "rent Dec 1 200 € with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "a day and a price, or 1 200"),
    QACase(text: "party Dec 3 100 guests 500 with Maya", locale: "en_US", amount: "500", people: ["Maya"], note: "a day and a count"),
    QACase(text: "gas $3.499 with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "3.50 or 3,499"),
    QACase(text: "hotel €3.499 with Alex", locale: "en_US", amount: "3499", currency: "EUR", people: ["Alex Kim"], note: "euros group with points"),
    QACase(text: "taxi 5 USD 45 with Maya", locale: "en_US", amount: nil, people: ["Maya"], note: "whose currency"),
    QACase(text: "dinner 60 USD 4 people with Maya", locale: "en_US", amount: "60", people: ["Maya"], note: "a count has no currency"),
    QACase(text: "2 x Rs 500 tickets with Rahul", locale: "en_IN", amount: nil, people: ["Rahul"], note: "a count and a price"),
    QACase(text: "hôtel INR 2 00 000 avec Louis", locale: "fr_FR", amount: "200000", currency: "INR", people: ["Louis"], note: "spaced lakh"),
    QACase(text: "hotel 2024 45€ with Priya", locale: "en_US", amount: nil, people: ["Priya Shah"], note: "2024 may be a year or the price"),
    QACase(text: "dinner 60 with Sam, 20 less for him", locale: "en_US", amount: "60", people: ["Sam Lee"], note: "him is nobody new"),
    QACase(text: "Sam owes me 2k for the hotel", locale: "en_US", amount: "2000", people: ["Sam Lee"], payer: "me", split: "exact:Sam Lee:2000.00", note: "owed in thousands"),
    QACase(text: "hotel 3 Dec 2 nights 1 200 € with Harry", locale: "en_GB", amount: "1200", currency: "EUR", people: ["Harry"], note: "a day, then a count"),
    QACase(text: "hotel 1 200.00 yen with Maya", locale: "en_US", amount: nil, people: ["Maya"], note: "yen have no decimals"),
    QACase(text: "dinner $30 March 16, 2025 with Alex", locale: "en_US", amount: "30", people: ["Alex Kim"], note: "a price, then the date"),
    QACase(text: "dinner 25 dollars 17 March with Maya", locale: "en_US", amount: "25", people: ["Maya"], note: "a day is no cents"),
    QACase(text: "taxi 5 CAD $45 with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"], note: "two prices, or a count and one"),
    QACase(text: "flight 511 4 tickets with Priya", locale: "en_US", amount: nil, people: ["Priya Shah"], note: "a flight and a count, or the fare"),
]

enum Verdict: String { case right, flagged, missed, silentWrong }

struct FormOutcome {
    var amount: Money?
    var people: [String] = []      // resolved member names
    var flagged: [String] = []     // unmatched + ambiguous shown to the user
    var payer: String = "me"       // resolved; "me" default; "?x" if unmatched
    var split: String = ""
    var title = ""
    var category = ""
}

/// Mirrors ExpenseFormModel.apply(quickAdd:) for the parts that decide money and people.
func applyLikeForm(_ draft: QuickAddDraft, members others: [String], locale: Locale) -> FormOutcome {
    var out = FormOutcome()
    let me = "Me Myself"
    let all = [me] + others
    let resolver = NameResolver(candidates: all)
    func member(_ name: String) -> String? { resolver.matchingCandidate(for: name) }
    if let amount = draft.amount {
        let text = AmountInput.text(for: amount, locale: locale)
        out.amount = AmountInput.money(text, currencyCode: amount.currencyCode, locale: locale)
    }
    out.title = draft.title
    out.category = draft.category?.rawValue ?? ""
    var unmatched: [String] = []
    for name in draft.participantNames {
        if let m = member(name) { if m != me { out.people.append(m) } } else { unmatched.append(name) }
    }
    switch draft.payer {
    case .me: out.payer = "me"
    case .person(let n):
        if let m = member(n) { out.payer = m == me ? "me" : m; if m != me && !out.people.contains(m) { out.people.append(m) } }
        else { out.payer = "?" + n; if !unmatched.contains(n) { unmatched.append(n) } }
    case nil: out.payer = draft.doubts.contains(.payer) ? "?unsure" : "me"
    }
    func fmt(_ m: Money) -> String { m.plainString(locale: Locale(identifier: "en_US_POSIX")) }
    switch draft.splitHint {
    case .equal: out.split = "equal"
    case .adjustments(let s):
        out.split = s.map { "adj:\(member($0.name).map { $0 == me ? "me" : $0 } ?? "?" + $0.name):\(fmt($0.amount))" }.joined(separator: ",")
        for x in s where member(x.name) == nil && !unmatched.contains(x.name) { unmatched.append(x.name) }
    case .exactAmounts(let s):
        out.split = s.map { "exact:\(member($0.name).map { $0 == me ? "me" : $0 } ?? "?" + $0.name):\(fmt($0.amount))" }.joined(separator: ",")
        for x in s where member(x.name) == nil && !unmatched.contains(x.name) { unmatched.append(x.name) }
    case nil: break
    }
    out.flagged = unmatched
    return out
}

struct FieldScore { var right = 0, flagged = 0, missed = 0, silentWrong = 0, total = 0
    mutating func add(_ v: Verdict) { total += 1; switch v { case .right: right += 1; case .flagged: flagged += 1; case .missed: missed += 1; case .silentWrong: silentWrong += 1 } }
    var line: String { "right \(right)/\(total) (\(total == 0 ? 0 : right * 100 / total)%), flagged \(flagged), left blank \(missed), SILENTLY WRONG \(silentWrong)" }
}

func scoreAmount(_ c: QACase, _ o: FormOutcome) -> Verdict {
    let code = c.currency ?? currencyFor(c.locale)
    guard let want = c.amount else { return o.amount == nil ? .right : .silentWrong }
    guard let got = o.amount else { return .missed }
    let wantMinor = MinorUnitParser.minorUnits(from: want, currencyCode: code)!
    return got.minorUnits == wantMinor && got.currencyCode == code ? .right : .silentWrong
}

func scorePeople(_ c: QACase, _ o: FormOutcome) -> Verdict? {
    guard let want = c.people else { return o.people.isEmpty ? .right : .silentWrong }
    let wantSure = Set(want.filter { !$0.hasPrefix("?") })
    let wantFlag = want.filter { $0.hasPrefix("?") }
    let got = Set(o.people)
    let extra = got.subtracting(wantSure)
    if !extra.isEmpty { return .silentWrong }
    let missing = wantSure.subtracting(got)
    if missing.isEmpty && (wantFlag.isEmpty || !o.flagged.isEmpty) { return .right }
    if !o.flagged.isEmpty { return .flagged }
    // nobody named at all: the form keeps the group default (everyone), which is wrong but visible in the people row
    return .silentWrong
}

func scorePayer(_ c: QACase, _ o: FormOutcome) -> Verdict {
    let want = c.payer ?? "me"
    if want.hasPrefix("?") { return o.payer.hasPrefix("?") || o.flagged.contains(String(want.dropFirst())) ? .right : .silentWrong }
    if o.payer == want { return .right }
    if o.payer.hasPrefix("?") { return .flagged }
    return .silentWrong
}

func scoreSplit(_ c: QACase, _ o: FormOutcome) -> Verdict? {
    guard let want = c.split else { return nil }
    return o.split.contains(want) ? .right : (o.split.isEmpty ? .missed : .silentWrong)
}

/// Noon on 4 December 2026, so "yesterday" and "last Friday" read the same on every run.
let benchNow = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!

func runQuickAdd(useModel: Bool, verbose: Bool, cases qaCases: [QACase] = qaCases, label: String = "notes") async {
    var amount = FieldScore(), people = FieldScore(), payer = FieldScore(), split = FieldScore()
    var perLocale: [String: (Int, Int)] = [:]
    var allRight = 0, anySilent = 0
    let rules = RuleBasedQuickAddParser()
    let smart = SmartQuickAddParser()
    print("\n=== Quick add, \(useModel ? "SmartQuickAddParser (rules + on-device model)" : "RuleBasedQuickAddParser (no model)") — \(qaCases.count) \(label) ===")
    for c in qaCases {
        let members = c.members ?? defaultMembers(c.locale)
        let ctx = QuickAddContext(
            candidateNames: members, defaultCurrencyCode: currencyFor(c.locale), year: 2026,
            locale: Locale(identifier: c.locale), now: benchNow, calendar: Calendar(identifier: .gregorian)
        )
        let draft: QuickAddDraft
        if useModel { draft = await smart.parse(c.text, context: ctx) }
        else { draft = rules.parseNow(c.text, context: ctx) }
        let o = applyLikeForm(draft, members: members, locale: Locale(identifier: c.locale))
        let a = scoreAmount(c, o), p = scorePeople(c, o)!, y = scorePayer(c, o), s = scoreSplit(c, o)
        amount.add(a); people.add(p); payer.add(y); if let s { split.add(s) }
        let ok = a == .right && p == .right && y == .right && (s == nil || s == .right)
        if ok { allRight += 1 }
        if [a, p, y, s].contains(.silentWrong) { anySilent += 1 }
        var l = perLocale[c.locale] ?? (0, 0); l.1 += 1; if ok { l.0 += 1 }; perLocale[c.locale] = l
        if verbose && !ok {
            let amt = o.amount.map { "\($0.plainString(locale: Locale(identifier: "en_US_POSIX"))) \($0.currencyCode)" } ?? "blank"
            print("[\(c.locale)] \"\(c.text)\"  src=\(draft.source)")
            print("    amount \(a.rawValue): got \(amt), want \(c.amount ?? "blank") \(c.currency ?? currencyFor(c.locale))")
            if p != .right { print("    people \(p.rawValue): got \(o.people) flagged \(o.flagged), want \(c.people ?? [])") }
            if y != .right { print("    payer \(y.rawValue): got \(o.payer), want \(c.payer ?? "me")") }
            if let s, s != .right { print("    split \(s.rawValue): got \(o.split), want \(c.split!)") }
            print("    title \"\(o.title)\" category \(o.category)")
        }
    }
    print("-- amount: \(amount.line)")
    print("-- people: \(people.line)")
    print("-- payer:  \(payer.line)")
    print("-- split:  \(split.line)")
    print("-- whole note right: \(allRight)/\(qaCases.count) (\(allRight * 100 / qaCases.count)%), notes with anything silently wrong: \(anySilent)")
    for (k, v) in perLocale.sorted(by: { $0.key < $1.key }) { print("   \(k): \(v.0)/\(v.1) whole notes right") }
}

struct SCase { var q: String; var locale = "en_US"; var want: [String: String]; var twoSams = false }

let searchCases: [SCase] = [
    SCase(q: "dinners Sam paid in March", want: ["cat": "dining", "payer": "Sam Lee", "period": "2026-03"]),
    SCase(q: "rent over 500", want: ["cat": "rent", "min": "500"]),
    SCase(q: "coffee this week", want: ["cat": "drinks", "period": "2026-11-29..2026-12-06"]),
    SCase(q: "dinners paid last month", want: ["cat": "dining", "period": "2026-11"]),
    SCase(q: "expenses with Priya last week", want: ["with": "Priya Shah", "period": "2026-11-22..2026-11-29"]),
    SCase(q: "uber under $20", want: ["cat": "transport", "max": "20", "cur": "USD"]),
    SCase(q: "over 1,000", want: ["min": "1000"]),
    SCase(q: "under 50 euros", want: ["max": "50", "cur": "EUR"]),
    SCase(q: "over 50 dollars", want: ["min": "50", "cur": "USD"]),
    SCase(q: "what did I pay last month", want: ["payer": "me", "period": "2026-11"]),
    SCase(q: "things I paid for in october", want: ["payer": "me", "period": "2026-10", "terms": "things"]),
    SCase(q: "dinner in may", want: ["cat": "dining", "period": "2026-05"]),
    SCase(q: "groceries 2025", want: ["cat": "groceries", "period": "2025"]),
    SCase(q: "trip december 2025", want: ["period": "2025-12", "terms": "trip"]),
    SCase(q: "drinks with Sam Lee", want: ["cat": "drinks", "with": "Sam Lee"]),
    SCase(q: "paid by me in november", want: ["payer": "me", "period": "2026-11"]),
    SCase(q: "hotel last 3 months", want: ["cat": "lodging", "period": "2026-09-04..2026-12-05"]),
    SCase(q: "lunch above 25", want: ["cat": "dining", "min": "25"]),
    SCase(q: "taxi between 10 and 20", want: ["cat": "transport", "min": "10", "max": "20"]),
    SCase(q: "Priya's dinners", want: ["cat": "dining", "with": "Priya Shah"]),
    SCase(q: "gas last week", want: ["cat": "fuel", "period": "2026-11-22..2026-11-29"]),
    SCase(q: "dinner more than 100", want: ["cat": "dining", "min": "100"]),
    SCase(q: "expenses yesterday", want: ["period": "2026-12-03..2026-12-04"]),
    SCase(q: "spent at least 200 on flights", want: ["cat": "travel", "min": "200"]),
    SCase(q: "dinners in jan", want: ["cat": "dining", "period": "2026-01"]),
    SCase(q: "bills over 100 this year", want: ["cat": "utilities", "min": "100", "period": "2026"]),
    SCase(q: "Alex paid for drinks", want: ["cat": "drinks", "payer": "Alex Kim"]),
    SCase(q: "drinks Alex bought", want: ["cat": "drinks", "payer": "Alex Kim"]),
    SCase(q: "rent 2000", want: ["cat": "rent", "terms": "2000"]),
    SCase(q: "sam", want: ["with": "Sam Lee"]),
    SCase(q: "dinners with Sam in march over 50", want: ["cat": "dining", "with": "Sam Lee", "period": "2026-03", "min": "50"]),
    SCase(q: "dinners with sam", want: ["cat": "dining", "terms": "sam"], twoSams: true),
    SCase(q: "dinners I paid", want: ["cat": "dining", "payer": "me"]),
    SCase(q: "lunch with José", want: ["cat": "dining", "with": "José Ruiz"]),
    SCase(q: "lunch with jose", want: ["cat": "dining", "with": "José Ruiz"]),
    SCase(q: "may dinners with sam", want: ["cat": "dining", "with": "Sam Lee", "period": "2026-05"]),
    SCase(q: "over €50", want: ["min": "50", "cur": "EUR"]),
    SCase(q: "under 20 bucks", want: ["max": "20", "cur": "USD"]),
    SCase(q: "concert tickets in august", want: ["cat": "entertainment", "period": "2026-08", "terms": "concert"]),
    SCase(q: "dinner last friday", want: ["cat": "dining", "period": "2026-11-27..2026-11-28"]),
    // other locales
    SCase(q: "rent under 1.500", locale: "de_DE", want: ["cat": "rent", "max": "1500"]),
    SCase(q: "unter 12,50", locale: "de_DE", want: ["max": "12.5"]),
    SCase(q: "über 50 Euro", locale: "de_DE", want: ["min": "50", "cur": "EUR"]),
    SCase(q: "Essen im März", locale: "de_DE", want: ["cat": "dining", "period": "2026-03"]),
    SCase(q: "dinner under 12,50", locale: "de_DE", want: ["cat": "dining", "max": "12.5"]),
    SCase(q: "dîner plus de 50", locale: "fr_FR", want: ["cat": "dining", "min": "50"]),
    SCase(q: "rent over 1,00,000", locale: "en_IN", want: ["cat": "rent", "min": "100000"]),
    SCase(q: "taxi over 1 000", locale: "fr_FR", want: ["cat": "transport", "min": "1000"]),
    SCase(q: "ramen under 1,200", locale: "ja_JP", want: ["max": "1200", "terms": "ramen"]),
    SCase(q: "dinner over 1,000", locale: "en_GB", want: ["cat": "dining", "min": "1000"]),
    // currency signs and words
    SCase(q: "over US$50", want: ["min": "50", "cur": "USD"]),
    SCase(q: "taxi under HK$80", want: ["cat": "transport", "max": "80", "cur": "HKD"]),
    SCase(q: "over $50 CAD", want: ["min": "50", "cur": "CAD"]),
    SCase(q: "over ₱500", want: ["min": "500", "cur": "PHP"]),
    SCase(q: "dinner under ￥1200", want: ["cat": "dining", "max": "1200", "cur": "JPY"]),
    SCase(q: "over 50 kr", want: ["min": "50", "cur": "SEK"]),
    SCase(q: "taxi between $10 and $20", want: ["cat": "transport", "min": "10", "max": "20", "cur": "USD"]),
]

func describe(_ f: SearchFilter, people: [Person], cal: Calendar) -> [String: String] {
    var d: [String: String] = [:]
    if let c = f.category { d["cat"] = c.rawValue }
    func name(_ id: PersonID?) -> String? { id.flatMap { id in people.first { $0.id == id }.map { $0.isMe ? "me" : $0.name } } }
    if let p = name(f.payer) { d["payer"] = p }
    if let p = name(f.participant) { d["with"] = p }
    if let r = f.period {
        let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.locale = Locale(identifier: "en_US_POSIX")
        let mi = cal.dateInterval(of: .month, for: r.lowerBound), yi = cal.dateInterval(of: .year, for: r.lowerBound)
        if mi?.start == r.lowerBound && mi?.end == r.upperBound { fmt.dateFormat = "yyyy-MM"; d["period"] = fmt.string(from: r.lowerBound) }
        else if yi?.start == r.lowerBound && yi?.end == r.upperBound { fmt.dateFormat = "yyyy"; d["period"] = fmt.string(from: r.lowerBound) }
        else { fmt.dateFormat = "yyyy-MM-dd"; d["period"] = fmt.string(from: r.lowerBound) + ".." + fmt.string(from: r.upperBound) }
    }
    if let m = f.minAmount { d["min"] = "\(m)" }
    if let m = f.maxAmount { d["max"] = "\(m)" }
    if let c = f.amountCurrency { d["cur"] = c }
    if !f.terms.isEmpty { d["terms"] = f.terms.joined(separator: " ").lowercased() }
    return d
}

func runSearch(verbose: Bool) {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
    cal.firstWeekday = 1
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    let base = [Person(name: "Me", kind: .me), Person(name: "Sam Lee"), Person(name: "Priya Shah"), Person(name: "Alex Kim"), Person(name: "José Ruiz"), Person(name: "Maya")]
    var right = 0, silent = 0
    print("\n=== Search, NaturalSearchParser — \(searchCases.count) questions ===")
    for c in searchCases {
        let people = c.twoSams ? base + [Person(name: "Sam Patel")] : base
        let f = NaturalSearchParser(people: people, now: now, calendar: cal, locale: Locale(identifier: c.locale)).parse(c.q)
        let got = describe(f, people: people, cal: cal)
        if got == c.want { right += 1; continue }
        silent += 1
        if verbose { print("[\(c.locale)] \"\(c.q)\"\n    got  \(got.sorted { $0.key < $1.key })\n    want \(c.want.sorted { $0.key < $1.key })") }
    }
    print("-- search filters right: \(right)/\(searchCases.count) (\(right * 100 / searchCases.count)%)")
}

let categoryCases: [(String, ExpenseCategoryHint?)] = [
    ("Dinner at Nobu", .food), ("Pizza night", .food), ("Uber to airport", .transport), ("Lyft home", .transport),
    ("Groceries", .groceries), ("Costco run", .groceries), ("Beers at the pub", .drinks), ("Starbucks", .drinks),
    ("Flight to Lisbon", .travel), ("Airbnb Lisbon", .lodging), ("Hotel 2 nights", .lodging), ("Movie night", .entertainment),
    ("Electric bill", .utilities), ("Internet", .utilities), ("Rent December", .rent), ("Pharmacy", .health),
    ("Birthday gift for Maya", .gifts), ("Gas for the road trip", .transport), ("Gas bill", .utilities),
    ("Water park tickets", .entertainment), ("Bottled water", .groceries), ("Train to Paris", .travel),
    ("Subway sandwich", .food), ("Subway fare", .transport), ("Phone case", .shopping), ("Phone bill", .utilities),
    ("Ice cream", .food), ("Coffee beans", .groceries), ("Wine for the party", .drinks), ("Cleaning supplies", .groceries),
    ("Concert tickets", .entertainment), ("Parking", .transport), ("Car rental", .travel), ("Laundry", .utilities),
    ("Dog food", .groceries), ("Vet visit", .health), ("Haircut", .health), ("Netflix", .entertainment),
    ("Spotify family", .entertainment), ("IKEA furniture", .shopping), ("Target run", .shopping),
    ("Bruschetta and pasta", .food), ("Ski passes", .entertainment), ("Museum entry", .entertainment),
    ("Wedding present", .gifts), ("Booking.com", .lodging), ("Mortgage", .rent), ("Plumber", .rent),
    ("Abendessen", .food), ("Einkauf Supermarkt", .groceries), ("Courses Carrefour", .groceries), ("Dîner", .food),
    ("Tanken", .transport), ("Miete", .rent), ("ラーメン", .food), ("Deposit for the cabin", .lodging),
    ("Security deposit", .rent), ("Tickets to Rome", .travel), ("Train tickets", .travel), ("Club entry", .entertainment),
    ("Golf club membership", .entertainment), ("Taxi tip", .transport), ("Book club snacks", .food),
    ("Market lunch", .food), ("Delivery fee", .food), ("Moving truck", .transport),
]

func runCategory(useModel: Bool, verbose: Bool) async {
    var right = 0, wrong = 0, none = 0
    let keyword = KeywordCategorySuggester()
    let full = CategorySuggester()
    print("\n=== Category, \(useModel ? "CategorySuggester (keywords, model, embedding)" : "keyword table only") — \(categoryCases.count) titles ===")
    for (title, want) in categoryCases {
        let got = useModel ? await full.suggest(title: title, merchant: nil) : keyword.suggestNow(title: title, merchant: nil)
        if got?.category == want { right += 1 }
        else if got == nil { none += 1; if verbose { print("  none   \"\(title)\" want \(want?.rawValue ?? "-")") } }
        else { wrong += 1; if verbose { print("  WRONG  \"\(title)\" -> \(got!.category.rawValue) (\(got!.source)), want \(want?.rawValue ?? "-")") } }
    }
    print("-- category right \(right)/\(categoryCases.count) (\(right * 100 / categoryCases.count)%), no guess \(none), set confidently wrong \(wrong)")
}

// MARK: - Fresh notes

/// Notes written after the fixes were planned and never tuned on. Kept apart, so their score shows how the
/// rules do on wording nobody fitted them to.
let freshCases: [QACase] = [
    QACase(text: "brunch 54 with Priya and Alex", locale: "en_US", amount: "54", people: ["Priya Shah", "Alex Kim"]),
    QACase(text: "Alex owes me 35 for the concert", locale: "en_US", amount: "35", people: ["Alex Kim"], payer: "me", split: "exact:Alex Kim:35.00"),
    QACase(text: "I owe Priya 22 for groceries", locale: "en_US", amount: "22", people: ["Priya Shah"], payer: "Priya Shah"),
    QACase(text: "Maya paid back 40", locale: "en_US", amount: nil, note: "repayment"),
    QACase(text: "settled up with Alex 75", locale: "en_US", amount: nil, note: "repayment"),
    QACase(text: "gas 52 with alex, he paid", locale: "en_US", amount: "52", people: ["Alex Kim"], payer: "Alex Kim"),
    QACase(text: "tacos 18 each with Maya and Alex", locale: "en_US", amount: "54", people: ["Maya", "Alex Kim"]),
    QACase(text: "tacos 18 each", locale: "en_US", amount: nil),
    QACase(text: "Booth 9 with Maya", locale: "en_US", amount: nil, people: ["Maya"]),
    QACase(text: "Burgers for 4 with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"]),
    QACase(text: "Lunch at 1 with Priya", locale: "en_US", amount: nil, people: ["Priya Shah"]),
    QACase(text: "wine 30 plus 15% tip with Maya", locale: "en_US", amount: "34.50", people: ["Maya"]),
    QACase(text: "3 beers at 7 each with Alex", locale: "en_US", amount: "21", people: ["Alex Kim"]),
    QACase(text: "cabin 3 nights 200 a night with Priya", locale: "en_US", amount: "600", people: ["Priya Shah"]),
    QACase(text: "brunch thirty two fifty with maya", locale: "en_US", amount: "32.50", people: ["Maya"]),
    QACase(text: "snacks nine ninety nine with alex", locale: "en_US", amount: "9.99", people: ["Alex Kim"]),
    QACase(text: "3 pounds of apples for 6 with Maya", locale: "en_US", amount: "6", people: ["Maya"]),
    QACase(text: "lunch 30 with Alex Kim", locale: "en_US", amount: "30", people: ["Alex Kim"], members: ["Alex Kim", "Alex Ruiz", "Maya"]),
    QACase(text: "lunch 30 with alex", locale: "en_US", amount: "30", people: ["?Alex"], members: ["Alex Kim", "Alex Ruiz", "Maya"]),
    QACase(text: "Alex paid 30 for lunch", locale: "en_US", amount: "30", people: ["?Alex"], payer: "?Alex", members: ["Alex Kim", "Alex Ruiz", "Maya"]),
    QACase(text: "Maya paid for Alex and me, 45 dinner", locale: "en_US", amount: "45", people: ["Maya", "Alex Kim"], payer: "Maya"),
    QACase(text: "movie 28 with Priya Alex", locale: "en_US", amount: "28", people: ["Priya Shah", "Alex Kim"]),
    QACase(text: "coffee 9 w Maya", locale: "en_US", amount: "9", people: ["Maya"]),
    QACase(text: "concert 120 on Nov 21 with Alex", locale: "en_US", amount: "120", people: ["Alex Kim"]),
    QACase(text: "ice cream 4 pounds 20 with Amelia", locale: "en_GB", amount: "4.20", people: ["Amelia"]),
    QACase(text: "crisps 65p with Harry", locale: "en_GB", amount: "0.65", people: ["Harry"]),
    QACase(text: "Harry owes me 12 for the cinema", locale: "en_GB", amount: "12", people: ["Harry"], payer: "me", split: "exact:Harry:12.00"),
    QACase(text: "flat rent 3 lakh with Neha", locale: "en_IN", amount: "300000", people: ["Neha"]),
    QACase(text: "car 2 crore with Rahul", locale: "en_IN", amount: "20000000", people: ["Rahul"]),
    QACase(text: "Aditya owes me 250 for snacks", locale: "en_IN", amount: "250", people: ["Aditya"], payer: "me", split: "exact:Aditya:250.00"),
    QACase(text: "Kino 30 mit Anna und Jonas", locale: "de_DE", amount: "30", people: ["Anna", "Jonas"]),
    QACase(text: "Anna hat 45 für Pizza bezahlt", locale: "de_DE", amount: "45", people: ["Anna"], payer: "Anna"),
    QACase(text: "Miete 1 450 € mit Lea", locale: "de_DE", amount: "1450", people: ["Lea"]),
    QACase(text: "cinéma 22 avec Hugo et Chloé", locale: "fr_FR", amount: "22", people: ["Hugo", "Chloé"]),
    QACase(text: "Camille a payé 54 pour le resto", locale: "fr_FR", amount: "54", people: ["Camille"], payer: "Camille"),
    QACase(text: "location 3\u{00A0}400 € avec Louis", locale: "fr_FR", amount: "3400", people: ["Louis"]),
    QACase(text: "hotel 4万 with Ren", locale: "ja_JP", amount: "40000", people: ["Ren"]),
    QACase(text: "table 8 lunch 96 with Maya", locale: "en_US", amount: "96", people: ["Maya"]),
    QACase(text: "Booth 9 with Maya", locale: "en_US", amount: nil, people: ["Maya"]),
    QACase(text: "locker 14 rental 6 with Maya", locale: "en_US", amount: "6", people: ["Maya"]),
    QACase(text: "suite 12 breakfast 48 with Maya", locale: "en_US", amount: "48", people: ["Maya"]),
    QACase(text: "ランチ ２０００ with Ren", locale: "ja_JP", amount: "2000", people: ["Ren"]),
    QACase(text: "taxi NT$350 with Maya", locale: "en_US", amount: "350", currency: "TWD", people: ["Maya"]),
    QACase(text: "souvenirs C$28.50 with Priya", locale: "en_US", amount: "28.50", currency: "CAD", people: ["Priya Shah"]),
    QACase(text: "falafel 32 ₪ with Alex", locale: "en_US", amount: "32", currency: "ILS", people: ["Alex Kim"]),
    QACase(text: "museum 1 500 ₽ with Maya", locale: "en_US", amount: "1500", currency: "RUB", people: ["Maya"]),
    QACase(text: "train 45 CHF on Nov 8 2025 with Alex", locale: "en_US", amount: "45", currency: "CHF", people: ["Alex Kim"]),
    QACase(text: "hostel 8 March 2025 64 with Priya", locale: "en_US", amount: "64", people: ["Priya Shah"]),
    QACase(text: "dinner 75 on 21st of November, 2025 with Maya", locale: "en_US", amount: "75", people: ["Maya"]),
    QACase(text: "boat trip R$ 240 with Alex", locale: "en_US", amount: "240", currency: "BRL", people: ["Alex Kim"]),
    QACase(text: "pho ₫180000 with Alex", locale: "en_US", amount: "180000", currency: "VND", people: ["Alex Kim"]),
    QACase(text: "karaoke CNY ¥320 with Maya", locale: "en_US", amount: "320", currency: "CNY", people: ["Maya"]),
    QACase(text: "gym December 2025 55 with Alex", locale: "en_US", amount: "55", people: ["Alex Kim"]),
    QACase(text: "sauna 18,750 KWD with Maya", locale: "en_US", amount: "18750", currency: "KWD", people: ["Maya"]),
    QACase(text: "scooter INR 3 750 with Neha", locale: "en_IN", amount: "3750", people: ["Neha"]),
    QACase(text: "villa THB 14 300 with Maya", locale: "en_US", amount: "14300", currency: "THB", people: ["Maya"]),
    QACase(text: "Hotel CHF 2 150 mit Anna", locale: "de_DE", amount: "2150", currency: "CHF", people: ["Anna"]),
    QACase(text: "conference ZAR 8 950.00 with Alex", locale: "en_US", amount: "8950", currency: "ZAR", people: ["Alex Kim"]),
    QACase(text: "jeep IDR 1 750 000 with Maya", locale: "en_US", amount: "1750000", currency: "IDR", people: ["Maya"]),
    QACase(text: "Alex owes me 3 600 for flights", locale: "en_US", amount: "3600", people: ["Alex Kim"], payer: "me"),
    QACase(text: "covered 1 900 for the cabin with Maya", locale: "en_US", amount: "1900", people: ["Maya"]),
    QACase(text: "museum passes 4 180 with Maya", locale: "en_US", amount: nil, people: ["Maya"]),
    QACase(text: "brunch Nov 9 215 with Maya", locale: "en_US", amount: nil, people: ["Maya"], note: "a day and a price, or 9,215"),
    QACase(text: "paint 3 250 ml tins 48 with Maya", locale: "en_US", amount: "48", people: ["Maya"]),
    QACase(text: "Airbnb 21st of June 1 450 € with Priya", locale: "en_US", amount: "1450", currency: "EUR", people: ["Priya Shah"]),
    QACase(text: "ferry Aug 9 1 150.00 with Alex", locale: "en_US", amount: "1150", people: ["Alex Kim"]),
    QACase(text: "gate 14 USD 1 340 with Maya", locale: "en_US", amount: "1340", people: ["Maya"]),
    QACase(text: "villa Oct 60 000 INR with Priya", locale: "en_US", amount: "60000", currency: "INR", people: ["Priya Shah"]),
    QACase(text: "train 8 Jan 2 050 kr with Harry", locale: "en_GB", amount: "2050", currency: "SEK", people: ["Harry"]),
    QACase(text: "table 12 1 080 € avec Camille", locale: "fr_FR", amount: "1080", people: ["Camille"]),
    QACase(text: "locker 6 150 euros with Alex", locale: "en_US", amount: nil, people: ["Alex Kim"]),
    QACase(text: "concert Sept. 5 CAD $85 with Maya", locale: "en_US", amount: "85", currency: "CAD", people: ["Maya"]),
]

// MARK: - Search with the model

/// The questions the model reads in the app (three words or more), checked by `SearchIntentValidator`.
func runSearchModel(verbose: Bool) async {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
    cal.firstWeekday = 1
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    let base = [Person(name: "Me", kind: .me), Person(name: "Sam Lee"), Person(name: "Priya Shah"), Person(name: "Alex Kim"), Person(name: "José Ruiz"), Person(name: "Maya")]
    let reader = FoundationModelsSearchReader()
    guard reader.isAvailable else { print("\n(the on-device model is not available)"); return }
    var right = 0, asked = 0, wrongPart = 0
    print("\n=== Search, model reading checked by SearchIntentValidator ===")
    for c in searchCases where c.q.split(separator: " ").count >= 3 {
        let people = c.twoSams ? base + [Person(name: "Sam Patel")] : base
        guard let reading = try? await reader.read(c.q, names: people.filter { !$0.isMe }.map(\.name)) else { continue }
        asked += 1
        let f = SearchIntentValidator(people: people, now: now, calendar: cal, locale: Locale(identifier: c.locale))
            .filter(from: reading, query: c.q)
        var got = describe(f, people: people, cal: cal)
        got["terms"] = nil
        var want = c.want
        want["terms"] = nil
        // a part left out is a miss; a part filled in wrong narrows the results wrongly
        let wrong = got.contains { want[$0.key] != $0.value }
        if got == want { right += 1 } else if wrong { wrongPart += 1 }
        if verbose, got != want { print("[\(c.locale)] \"\(c.q)\"\n    got  \(got.sorted { $0.key < $1.key })\n    want \(want.sorted { $0.key < $1.key })") }
    }
    print("-- search filters right (terms aside): \(right)/\(asked), with a wrong part: \(wrongPart)")
}

// MARK: - One note

func readOne(_ text: String, locale: String, useModel: Bool) async {
    let members = defaultMembers(locale)
    let ctx = QuickAddContext(
        candidateNames: members, defaultCurrencyCode: currencyFor(locale), year: 2026,
        locale: Locale(identifier: locale), now: benchNow, calendar: Calendar(identifier: .gregorian)
    )
    print("normalized: \(QuickAddText.normalized(text, locale: ctx.locale))")
    let draft = useModel ? await SmartQuickAddParser().parse(text, context: ctx) : RuleBasedQuickAddParser().parseNow(text, context: ctx)
    print(draft)
}

// MARK: - Entry

@main struct TextBench {
    static func main() async {
        let args = CommandLine.arguments
        let verbose = args.contains("-v")
        if args.count <= 1 || args.contains("help") {
            print("""
                text-bench qa | qam | fresh | freshm | search | searchm | cat | catm [-v]
                    qa      quick add notes with the rules only (qam: rules and the on-device model)
                    fresh   notes never tuned on, rules only (freshm: with the model)
                    search  search questions with the rules (searchm: the model's reading, checked)
                    cat     category titles from the keyword table (catm: with the model)
                    note "<text>" [locale] [-m]   prints how one note is read (-m: with the model)
                    -v      prints every note that is not fully right
                """)
            return
        }
        if let index = args.firstIndex(of: "note"), index + 1 < args.count {
            await readOne(args[index + 1], locale: index + 2 < args.count ? args[index + 2] : "en_US", useModel: args.contains("-m"))
            return
        }
        if args.contains("qa") { await runQuickAdd(useModel: false, verbose: verbose) }
        if args.contains("qam") { await runQuickAdd(useModel: true, verbose: verbose) }
        if args.contains("fresh") { await runQuickAdd(useModel: false, verbose: verbose, cases: freshCases, label: "fresh notes") }
        if args.contains("freshm") { await runQuickAdd(useModel: true, verbose: verbose, cases: freshCases, label: "fresh notes") }
        if args.contains("search") { runSearch(verbose: verbose) }
        if args.contains("searchm") { await runSearchModel(verbose: verbose) }
        if args.contains("cat") { await runCategory(useModel: false, verbose: verbose) }
        if args.contains("catm") { await runCategory(useModel: true, verbose: verbose) }
    }
}
