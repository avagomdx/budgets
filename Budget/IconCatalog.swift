import UIKit

/// Every icon you can give a category or savings goal, with words to find it by (English and Dutch).
/// They're SF Symbols; the ones this iOS version doesn't have are left out.
enum IconCatalog {
    struct Icon: Identifiable, Hashable {
        let symbol: String
        /// Lowercase words it's found by, from its name and the list below.
        let words: [String]
        var id: String { symbol }
        /// For VoiceOver: "cup and saucer".
        var title: String { symbol.replacingOccurrences(of: ".", with: " ") }
    }

    struct Group: Identifiable {
        let name: String
        /// Shown for the group in the quick menu.
        let symbol: String
        let icons: [Icon]
        var id: String { name }
    }

    static let groups: [Group] = source.map { item in
        let icons = item.icons.split(separator: "\n").compactMap { line -> Icon? in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let symbol = parts.first, !symbol.isEmpty, UIImage(systemName: symbol) != nil else { return nil }
            let words = symbol.split(separator: ".").map(String.init)
                + (parts.count > 1 ? parts[1].split(separator: " ").map(String.init) : [])
            return Icon(symbol: symbol, words: words.map(normalized))
        }
        return Group(name: item.name, symbol: item.symbol, icons: icons)
    }

    /// All icons once (some are in more than one group).
    static let all: [Icon] = {
        var seen: [String: Int] = [:]
        var result: [Icon] = []
        for group in groups {
            let groupWords = group.name.split(separator: " ").map { normalized(String($0)) }.filter { $0.count > 1 }
            for icon in group.icons {
                if let index = seen[icon.symbol] {
                    result[index] = Icon(symbol: icon.symbol, words: result[index].words + icon.words + groupWords)
                } else {
                    seen[icon.symbol] = result.count
                    result.append(Icon(symbol: icon.symbol, words: icon.words + groupWords))
                }
            }
        }
        return result
    }()

    static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).lowercased()
    }

    /// Icons that match every word you typed, the best matches first.
    static func search(_ text: String) -> [Icon] {
        let query = words(in: text)
        guard !query.isEmpty else { return [] }
        var found: [(icon: Icon, score: Int)] = []
        for icon in all {
            var score = 0
            for word in query {
                if icon.words.contains(word) {
                    score += 3
                } else if icon.words.contains(where: { $0.hasPrefix(word) }) {
                    score += 2
                } else if word.count >= 3, icon.words.contains(where: { $0.contains(word) }) {
                    score += 1
                } else {
                    score = -1
                    break
                }
            }
            if score > 0 { found.append((icon, score)) }
        }
        // A stable sort: the same score keeps the order of the list.
        return found.enumerated()
            .sorted { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }
            .map(\.element.icon)
    }

    /// Icons that go with a category's name ("Weekend trips" → suitcase, airplane…).
    static func suggestions(for name: String, limit: Int = 11) -> [Icon] {
        var result: [Icon] = []
        for word in words(in: name) where word.count >= 3 {
            // Also without the plural: "trips" finds "trip". Whole words only for short ones, so "car" isn't "card".
            let singular = word.count > 4 && word.hasSuffix("s") ? String(word.dropLast()) : word
            let matches = all.filter { icon in
                icon.words.contains { $0 == word || $0 == singular || (word.count >= 4 && $0.hasPrefix(singular)) }
            }
            for icon in matches where !result.contains(icon) {
                result.append(icon)
            }
        }
        return Array(result.prefix(limit))
    }

    private static func words(in text: String) -> [String] {
        normalized(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The group an icon is in (the first one).
    static func groupName(of symbol: String) -> String? {
        groups.first { $0.icons.contains { $0.symbol == symbol } }?.name
    }

    // MARK: The list

    private static let source: [(name: String, symbol: String, icons: String)] = [
        ("Food & drink", "fork.knife", """
        cart|groceries supermarket shopping boodschappen supermarkt winkelwagen
        basket|groceries market boodschappen mand markt
        fork.knife|restaurant dinner lunch eating dining food eten uiteten restaurant
        fork.knife.circle|restaurant dinner eating food eten
        cup.and.saucer|coffee tea cafe koffie thee
        mug|coffee tea beer koffie thee bier
        cup.and.heat.waves|coffee tea hot koffie thee
        wineglass|wine drinks bar alcohol wijn drank borrel
        waterbottle|water drink bidon fles drinken
        takeoutbag.and.cup.and.straw|takeaway fastfood burger delivery afhaal bezorgen snack
        birthday.cake|cake birthday bakery taart verjaardag bakker gebak
        carrot|vegetables healthy groente gezond wortel
        fish|seafood vis
        popcorn|snack cinema movie snoep bioscoop
        frying.pan|cooking kitchen koken pan keuken
        refrigerator|fridge kitchen koelkast keuken
        oven|baking kitchen bakken keuken
        stove|cooking kitchen fornuis koken
        microwave|kitchen magnetron keuken
        cooktop|cooking kitchen kookplaat koken
        """),
        ("House", "house", """
        house|home rent mortgage living huis wonen huur hypotheek
        house.lodge|cabin holiday cottage huisje vakantiehuis
        house.and.flag|home second huis
        building|apartment flat office appartement kantoor
        building.2|city apartment office stad kantoor gebouw
        sofa|living furniture couch bank meubels woonkamer inrichting
        chair|furniture stoel meubels
        chair.lounge|furniture lounge stoel relax
        table.furniture|furniture table tafel meubels
        bed.double|bedroom sleep hotel furniture slapen slaapkamer bed
        lamp.desk|light lamp bureaulamp licht
        lamp.floor|light lamp vloerlamp licht verlichting
        lamp.table|light lamp tafellamp licht
        lamp.ceiling|light lamp plafondlamp licht
        chandelier|light lamp kroonluchter
        lightbulb|light energy idea electricity lamp licht energie stroom idee
        fan|cooling ventilator koeling
        air.conditioner.horizontal|airco cooling klimaat koeling
        heater.vertical|heating warmth verwarming radiator
        humidifier|air luchtbevochtiger
        fireplace|fire warmth haard openhaard
        washer|laundry wasmachine was wassen
        dryer|laundry droger was
        dishwasher|kitchen vaatwasser afwas keuken
        sink|kitchen bathroom gootsteen wastafel
        toilet|bathroom wc
        shower|bathroom douche badkamer
        bathtub|bathroom bad badkamer
        spigot|water tap garden kraan tuin
        pipe.and.drop|plumbing water loodgieter leiding
        drop|water water
        bolt|electricity energy power stroom energie elektra
        flame|gas heating fire energy gas verwarming vuur
        powerplug|electricity power stekker stroom
        door.left.hand.closed|door deur
        door.garage.closed|garage garagedeur
        window.vertical.closed|window raam
        curtains.closed|window gordijnen
        blinds.vertical.closed|window jaloezieen
        stairs|trap
        key|keys lock rent sleutel huur
        lock|security safe slot beveiliging
        mailbox|post mail brievenbus
        trash|waste garbage afval vuilnis
        arrow.3.trianglepath|recycling waste recycle afval
        videoprojector|cinema beamer
        web.camera|security camera beveiliging
        """),
        ("DIY & garden", "hammer", """
        wrench.and.screwdriver|repair maintenance tools onderhoud reparatie gereedschap klussen
        hammer|diy tools building klussen bouwen hamer verbouwing
        screwdriver|tools repair schroevendraaier klussen
        wrench.adjustable|tools repair moersleutel reparatie
        paintbrush|painting decorate verven schilderen kwast
        paintbrush.pointed|painting art penseel
        level|tools waterpas klussen
        ruler|measure liniaal meten
        leaf|garden nature green plants tuin natuur blad planten
        tree|garden nature boom tuin natuur
        camera.macro|flower flowers garden plant bloem bloemen tuin
        sprinkler.and.droplets|garden water sproeier tuin
        shovel|garden schep tuin
        ladder|tools klussen
        """),
        ("Transport", "car", """
        car|auto vehicle driving auto rijden vervoer
        car.2|cars traffic autos
        car.side|auto vehicle auto
        suv.side|car vehicle auto
        truck.box|moving delivery van verhuizen vrachtwagen bestelbus
        truck.pickup.side|pickup vehicle auto
        convertible.side|cabrio car auto
        bolt.car|electric ev charging elektrisch laden auto
        fuelpump|fuel petrol gas diesel benzine tanken brandstof
        ev.charger|charging electric laadpaal laden elektrisch
        engine.combustion|motor garage maintenance motor onderhoud
        oilcan|oil garage maintenance olie onderhoud
        steeringwheel|driving car stuur rijles
        tire|wheel car band banden
        parkingsign.circle|parking parkeren
        parkingsign|parking parkeren
        road.lanes|toll highway weg tol snelweg
        licenseplate|car tax kenteken wegenbelasting
        bus|public transport ov bus openbaar vervoer
        bus.doubledecker|public transport bus
        tram|train public transport trein metro ov openbaar vervoer
        train.side.front.car|train public transport trein ov ns
        cablecar|ski lift kabelbaan
        bicycle|bike cycling fiets fietsen
        scooter|step moped scooter
        moped|scooter brommer
        motorcycle|motor motor
        figure.walk|walking lopen wandelen
        taxi|cab uber taxi
        signpost.right|directions road wegwijzer
        helmet|bike motor helm
        """),
        ("Travel", "airplane", """
        airplane|flight holiday vacation trip travel vliegen vakantie reis reizen vliegtuig
        airplane.departure|flight holiday vacation trip vertrek vakantie reis
        airplane.arrival|flight holiday trip aankomst reis
        suitcase|holiday vacation trip luggage travel koffer vakantie reis weekend
        suitcase.rolling|holiday vacation trip luggage koffer vakantie reis
        beach.umbrella|holiday vacation sun sea strand vakantie zon zee
        sailboat|boat sailing holiday boot zeilen
        ferry|boat cruise boot veerboot
        tent|camping holiday kamperen vakantie festival
        tent.2|camping holiday kamperen camping
        mountain.2|mountains hiking ski bergen wandelen wintersport
        water.waves|sea ocean swimming zee golven water
        snowflake|winter ski cold winter wintersport sneeuw
        map|travel route trip kaart reis
        mappin.and.ellipse|place location city plek locatie stad
        location|place gps locatie
        globe|world travel internet wereld reis
        globe.europe.africa|world europe travel wereld europa reis
        safari|compass travel kompas
        binoculars|view safari verrekijker
        camera|photo trip foto
        bed.double|hotel sleep overnachting
        ticket|tickets entrance kaartje toegang
        wallet.pass|ticket boarding pas
        flag|country vlag land
        """),
        ("Shopping", "bag", """
        bag|shopping store winkelen kopen tas winkel
        handbag|fashion bag handtas mode
        cart.badge.plus|shopping online winkelen
        tshirt|clothes clothing fashion kleding kleren mode shirt
        jacket|clothes winter jas kleding
        coat|clothes winter jas kleding
        hat.widebrim|clothes hoed
        hat.cap|clothes pet
        shoe|shoes sneakers schoenen
        shoe.2|shoes sneakers schoenen
        eyeglasses|glasses optician bril opticien
        sunglasses|glasses summer zonnebril
        watch.analog|watch jewelry horloge
        applewatch|watch horloge
        gift|present birthday cadeau verjaardag sinterklaas kerst
        giftcard|present voucher cadeaubon cadeaukaart
        shippingbox|package online delivery pakket bezorging bol
        storefront|shop store market winkel zaak
        tag|label price sale label prijs korting
        barcode|scan product
        qrcode|scan betalen
        crown|luxury jewelry luxe kroon koning prinses princess queen king
        sparkles|beauty luxury nails schoonheid glans nagels
        diamond|jewelry ring sieraden
        comb|hair kam kapper haar
        scissors|hair hairdresser barber kapper haar schaar
        umbrella|rain insurance regen paraplu
        duffle.bag|bag sport sporttas
        backpack|bag school rugzak
        """),
        ("Health & care", "heart", """
        heart|love health partner girlfriend boyfriend date liefde gezondheid vriendin vriend relatie
        cross.case|health doctor medical insurance zorg dokter medisch zorgverzekering ehbo
        cross|health pharmacy zorg apotheek
        cross.vial|lab blood bloed onderzoek
        pills|medicine pharmacy medicijnen apotheek pillen
        pill|medicine pharmacy medicijn apotheek
        tooth|dentist teeth tandarts tanden
        stethoscope|doctor hospital dokter huisarts ziekenhuis
        syringe|vaccine injection prik vaccinatie
        ivfluid.bag|hospital infuus ziekenhuis
        bandage|first aid pleister ehbo
        medical.thermometer|sick fever ziek koorts
        inhaler|asthma astma
        facemask|hospital mondkapje
        allergens|allergy allergie hooikoorts
        eye|optician eyes ogen opticien
        ear|hearing oor gehoor
        hearingdevice.ear|hearing gehoorapparaat
        mouth|dentist teeth lips makeup tandarts tanden mond lippen
        mustache|barber shaving baard snor scheren
        lungs|breathing longen
        brain|therapy mental psycholoog therapie hersenen
        brain.head.profile|therapy mental psycholoog therapie
        waveform.path.ecg|hospital heart hart ziekenhuis
        bolt.heart|cardio hart
        figure.mind.and.body|yoga wellness meditation meditatie ontspannen
        bubbles.and.sparkles|cleaning soap wellness schoonmaak zeep sauna
        hands.and.sparkles|cleaning wash schoonmaak handen
        hands.sparkles|cleaning nails schoonmaak nagels verzorging
        hand.raised|care hand zorg
        face.smiling|skin beauty happy huid verzorging blij
        zzz|sleep slapen rust
        """),
        ("Sport", "figure.run", """
        figure.run|running gym sport hardlopen sportschool
        dumbbell|gym fitness sport sportschool krachttraining
        figure.strengthtraining.traditional|gym fitness krachttraining sportschool
        figure.yoga|yoga pilates
        figure.pool.swim|swimming zwemmen zwembad
        figure.outdoor.cycle|cycling bike wielrennen fietsen
        figure.indoor.cycle|spinning gym
        figure.hiking|hiking walking wandelen bergen
        figure.climbing|climbing boulder klimmen boulderen
        figure.tennis|tennis padel
        figure.badminton|badminton
        figure.table.tennis|pingpong tafeltennis
        figure.golf|golf
        figure.soccer|football voetbal
        figure.basketball|basketbal
        figure.volleyball|volleybal
        figure.hockey|hockey
        figure.boxing|boxing boksen
        figure.martial.arts|judo karate vechtsport
        figure.dance|dancing dansen dansles
        figure.skiing.downhill|ski winter skien wintersport
        figure.snowboarding|snowboard winter wintersport
        figure.skating|ice skating schaatsen
        figure.surfing|surf zee
        figure.sailing|sailing zeilen
        figure.fishing|fishing vissen
        figure.equestrian.sports|horse riding paard paardrijden
        figure.bowling|bowling bowlen
        soccerball|football voetbal bal
        basketball|basketbal bal
        volleyball|volleybal bal
        football|american bal
        baseball|honkbal bal
        tennisball|tennis padel bal
        tennis.racket|tennis padel racket
        hockey.puck|ijshockey
        skateboard|skate
        skis|ski winter wintersport
        surfboard|surf zee
        oar.2.crossed|rowing canoe roeien kano
        sportscourt|field club veld vereniging
        trophy|prize win prijs beker
        medal|prize win medaille
        flag.checkered|race finish racen
        """),
        ("Fun & hobby", "gamecontroller", """
        gamecontroller|games gaming playstation xbox nintendo spelletjes leisure vrije tijd
        arcade.stick.console|games arcade spelletjes
        dice|games boardgame casino spelletjes bordspel gokken
        puzzlepiece|puzzle games puzzel hobby
        checkerboard.rectangle|chess games schaken dammen
        suit.spade|cards casino kaarten poker
        suit.club|cards kaarten
        film|movies cinema film bioscoop
        tv|television streaming netflix televisie kijken
        play.rectangle|video streaming youtube netflix
        play.circle|video streaming
        ticket|concert event theater tickets kaartjes uitje evenement
        theatermasks|theatre culture theater cultuur toneel
        music.note|music spotify concert muziek
        music.mic|karaoke concert zingen
        headphones|music podcast koptelefoon muziek
        guitars|music instrument gitaar muziekles
        pianokeys|music instrument piano muziekles
        radio|music muziek
        hifispeaker|music sound speaker geluid
        book|reading study boek lezen studie
        books.vertical|reading library boeken bibliotheek
        magazine|reading tijdschrift
        newspaper|news reading krant nieuws
        paintpalette|art creative kunst schilderen creatief hobby
        theatermask.and.paintbrush|art culture kunst cultuur
        photo|pictures foto
        camera|photo fotografie foto
        video|film camera
        party.popper|party celebration feest uitgaan feestje
        balloon|party birthday ballon feest verjaardag
        balloon.2|party birthday ballonnen feest
        fireworks|party newyear vuurwerk oudjaar feest
        wand.and.stars|magic toveren
        laser.burst|party club disco uitgaan
        figure.socialdance|dancing party dansen uitgaan
        moon.stars|night evening going out nacht avond uitgaan stappen
        """),
        ("Family & people", "person.2", """
        person|me personal ik persoonlijk zakgeld
        person.2|friends couple together vrienden samen partner stel
        person.3|group team friends groep vrienden familie
        figure.2|couple partner together stel samen
        figure.2.and.child.holdinghands|family kids gezin familie kinderen
        figure.and.child.holdinghands|child parent kind ouder opvang
        figure.child|kid child kind
        stroller|baby kinderwagen
        teddybear|baby toys kids speelgoed knuffel kind
        heart.circle|love partner relationship liefde relatie vriendin vriend
        heart.square|love liefde
        suit.heart|love cards liefde
        hands.clap|celebrate applaus
        hand.thumbsup|good like
        hand.wave|hello
        graduationcap|school study education studie school opleiding
        studentdesk|school klas
        backpack|school rugzak
        pencil.and.ruler|school supplies schoolspullen
        pencil|school writing schrijven
        gift|present cadeau
        crown|princess prince queen king prinses prins koningin
        star|favourite special favoriet
        """),
        ("Pets & animals", "pawprint", """
        pawprint|pet animal vet huisdier dier dierenarts
        dog|pet hond huisdier
        cat|pet kat poes huisdier
        bird|pet vogel
        fish|pet aquarium vis
        hare|rabbit pet konijn haas
        tortoise|turtle pet schildpad
        lizard|reptile pet hagedis
        ladybug|insect lieveheersbeestje
        ant|insect mier
        """),
        ("Money", "eurosign.circle", """
        creditcard|card payment bank pinpas betalen creditcard
        banknote|cash money savings contant geld sparen spaargeld
        eurosign.circle|euro money geld
        eurosign|euro money geld
        dollarsign.circle|dollar money geld
        sterlingsign.circle|pound money pond geld
        yensign.circle|yen money geld
        bitcoinsign.circle|crypto bitcoin
        wallet.bifold|wallet portemonnee
        building.columns|bank taxes government belasting gemeente overheid
        chart.line.uptrend.xyaxis|investing stocks beleggen aandelen investeren
        chart.pie|budget investing verdeling
        chart.bar|statistics statistiek
        percent|interest tax discount rente belasting korting
        arrow.left.arrow.right|transfer exchange overboeken wisselen
        eurosign.arrow.circlepath|refund exchange terugbetaling
        repeat|subscription recurring abonnement herhalen
        arrow.triangle.2.circlepath|subscription recurring abonnement
        shield|insurance security verzekering
        checkmark.shield|insurance security verzekering
        lifepreserver|insurance buffer emergency noodfonds verzekering
        doc.text|bill invoice document rekening factuur
        list.clipboard|bill administration administratie
        signature|contract handtekening
        scalemass|legal weight gewicht
        hourglass|saving time sparen tijd
        lock.shield|security insurance beveiliging
        """),
        ("Work & tech", "laptopcomputer", """
        briefcase|work business job werk zakelijk baan
        case|work business werk koffer
        folder|documents administration map administratie
        archivebox|storage opslag archief
        paperclip|office kantoor
        calendar|date planning kalender agenda
        laptopcomputer|computer work laptop werk
        desktopcomputer|computer pc
        iphone|phone mobile telefoon mobiel
        ipad|tablet
        airpods|headphones oortjes
        printer|office kantoor
        keyboard|computer toetsenbord
        computermouse|computer muis
        cpu|computer hardware chip
        externaldrive|storage backup opslag
        server.rack|hosting server
        wifi|internet provider
        wifi.router|internet provider modem
        antenna.radiowaves.left.and.right|network mobile netwerk
        simcard|phone mobile telefoon abonnement
        phone|call telefoon bellen
        envelope|mail post e-mail
        paperplane|send message bericht versturen
        message|chat bericht
        bubble.left.and.bubble.right|chat gesprek
        cloud|storage icloud opslag
        app.badge|apps software
        gearshape|settings instellingen
        cable.connector|cable kabel
        battery.100|power batterij accu
        terminal|code developer programmeren
        megaphone|marketing reclame
        """),
        ("Nature & weather", "sun.max", """
        sun.max|sun summer weather zon zomer weer
        sunrise|morning ochtend
        moon|night nacht
        cloud.sun|weather weer
        cloud.rain|rain weather regen weer
        wind|weather wind
        rainbow|pride regenboog
        snowflake|winter cold sneeuw
        thermometer.medium|temperature temperatuur
        leaf|nature green natuur
        tree|nature forest natuur bos
        mountain.2|nature natuur bergen
        water.waves|sea nature zee
        flame|fire vuur
        drop|water
        globe|world earth wereld aarde duurzaam
        """),
        ("Symbols", "star", """
        star|favourite special favoriet ster
        heart|love liefde hart
        crown|special luxury kroon
        bell|alarm reminder bel
        bookmark|save bladwijzer
        pin|important belangrijk
        flag|goal doel vlag
        target|goal doel
        clock|time tijd klok
        alarm|time wekker
        stopwatch|time sport tijd
        bolt|energy fast energie
        atom|science wetenschap
        infinity|always altijd oneindig
        number|count nummer
        circle|shape cirkel
        square|shape vierkant
        triangle|shape driehoek
        hexagon|shape
        seal|badge zegel
        checkmark.seal|done goal klaar doel
        exclamationmark.triangle|warning fine boete let op
        questionmark.circle|unknown onbekend
        ellipsis.circle|other misc overig diversen anders
        ellipsis|other misc overig
        """),
    ]
}
