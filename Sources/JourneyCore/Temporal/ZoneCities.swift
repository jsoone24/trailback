import Foundation

/// The city a time zone is named by ("VVV" in a date pattern) in Korean and English, for every zone Foundation knows, taken from ICU
/// (the Unicode CLDR names, as macOS 27 shows them). Read where Foundation's formatter cannot be used (`ZoneFormatter`).
enum ZoneCities {
    /// The city of `identifier`; for a zone without one (UTC, Etc/GMT+3), ICU's word for an unknown place.
    static func name(_ identifier: String, korean: Bool) -> String {
        guard let names = table[identifier] else { return korean ? "알 수 없는 장소" : "Unknown City" }
        return korean ? names.korean : names.english
    }
    static let table: [String: (korean: String, english: String)] = {
        var table: [String: (korean: String, english: String)] = [:]
        for line in lines.split(separator: "\n") {
            let fields = line.split(separator: "|")
            if fields.count == 3 { table[String(fields[0])] = (String(fields[1]), String(fields[2])) }
        }
        return table
    }()
    private static let lines = """
    ART|카이로|Cairo
    AST|앵커리지|Anchorage
    Africa/Abidjan|아비장|Abidjan
    Africa/Accra|아크라|Accra
    Africa/Addis_Ababa|아디스아바바|Addis Ababa
    Africa/Algiers|알제|Algiers
    Africa/Asmara|아스메라|Asmara
    Africa/Bamako|바마코|Bamako
    Africa/Bangui|방기|Bangui
    Africa/Banjul|반줄|Banjul
    Africa/Bissau|비사우|Bissau
    Africa/Blantyre|블랜타이어|Blantyre
    Africa/Brazzaville|브라자빌|Brazzaville
    Africa/Bujumbura|부줌부라|Bujumbura
    Africa/Cairo|카이로|Cairo
    Africa/Casablanca|카사블랑카|Casablanca
    Africa/Ceuta|세우타|Ceuta
    Africa/Conakry|코나크리|Conakry
    Africa/Dakar|다카르|Dakar
    Africa/Dar_es_Salaam|다르에스살람|Dar es Salaam
    Africa/Djibouti|지부티|Djibouti
    Africa/Douala|두알라|Douala
    Africa/El_Aaiun|엘아이운|El Aaiún
    Africa/Freetown|프리타운|Freetown
    Africa/Gaborone|가보로네|Gaborone
    Africa/Harare|하라레|Harare
    Africa/Johannesburg|요하네스버그|Johannesburg
    Africa/Juba|주바|Juba
    Africa/Kampala|캄팔라|Kampala
    Africa/Khartoum|카르툼|Khartoum
    Africa/Kigali|키갈리|Kigali
    Africa/Kinshasa|킨샤사|Kinshasa
    Africa/Lagos|라고스|Lagos
    Africa/Libreville|리브르빌|Libreville
    Africa/Lome|로메|Lomé
    Africa/Luanda|루안다|Luanda
    Africa/Lubumbashi|루붐바시|Lubumbashi
    Africa/Lusaka|루사카|Lusaka
    Africa/Malabo|말라보|Malabo
    Africa/Maputo|마푸토|Maputo
    Africa/Maseru|마세루|Maseru
    Africa/Mbabane|음바바네|Mbabane
    Africa/Mogadishu|모가디슈|Mogadishu
    Africa/Monrovia|몬로비아|Monrovia
    Africa/Nairobi|나이로비|Nairobi
    Africa/Ndjamena|엔자메나|N’Djamena
    Africa/Niamey|니아메|Niamey
    Africa/Nouakchott|누악쇼트|Nouakchott
    Africa/Ouagadougou|와가두구|Ouagadougou
    Africa/Porto-Novo|포르토노보|Porto-Novo
    Africa/Sao_Tome|상투메|São Tomé
    Africa/Timbuktu|바마코|Bamako
    Africa/Tripoli|트리폴리|Tripoli
    Africa/Tunis|튀니스|Tunis
    Africa/Windhoek|빈트후크|Windhoek
    America/Adak|에이닥|Adak
    America/Anchorage|앵커리지|Anchorage
    America/Anguilla|앙귈라|Anguilla
    America/Antigua|안티과|Antigua
    America/Araguaina|아라과이나|Araguaína
    America/Argentina/Buenos_Aires|부에노스 아이레스|Buenos Aires
    America/Argentina/Catamarca|카타마르카|Catamarca
    America/Argentina/Cordoba|코르도바|Córdoba
    America/Argentina/Jujuy|후후이|Jujuy
    America/Argentina/La_Rioja|라 리오하|La Rioja
    America/Argentina/Mendoza|멘도사|Mendoza
    America/Argentina/Rio_Gallegos|리오 가예고스|Río Gallegos
    America/Argentina/Salta|살타|Salta
    America/Argentina/San_Juan|산후안|San Juan
    America/Argentina/San_Luis|산루이스|San Luis
    America/Argentina/Tucuman|투쿠만|Tucumán
    America/Argentina/Ushuaia|우수아이아|Ushuaia
    America/Aruba|아루바|Aruba
    America/Asuncion|아순시온|Asunción
    America/Atikokan|코랄하버|Atikokan
    America/Atka|에이닥|Adak
    America/Bahia|바히아|Bahia
    America/Bahia_Banderas|바이아 반데라스|Bahía de Banderas
    America/Barbados|바베이도스|Barbados
    America/Belem|벨렘|Belém
    America/Belize|벨리즈|Belize
    America/Blanc-Sablon|블랑 사블롱|Blanc-Sablon
    America/Boa_Vista|보아 비스타|Boa Vista
    America/Bogota|보고타|Bogotá
    America/Boise|보이시|Boise
    America/Cambridge_Bay|케임브리지 베이|Cambridge Bay
    America/Campo_Grande|캄포 그란데|Campo Grande
    America/Cancun|칸쿤|Cancún
    America/Caracas|카라카스|Caracas
    America/Cayenne|카옌|Cayenne
    America/Cayman|케이맨|Cayman
    America/Chicago|시카고|Chicago
    America/Chihuahua|치와와|Chihuahua
    America/Ciudad_Juarez|시우다드후아레스|Ciudad Juárez
    America/Coral_Harbour|코랄하버|Atikokan
    America/Costa_Rica|코스타리카|Costa Rica
    America/Coyhaique|코이아이케|Coyhaique
    America/Creston|크레스톤|Creston
    America/Cuiaba|쿠이아바|Cuiabá
    America/Curacao|퀴라소|Curaçao
    America/Danmarkshavn|덴마크샤븐|Danmarkshavn
    America/Dawson|도슨|Dawson
    America/Dawson_Creek|도슨크릭|Dawson Creek
    America/Denver|덴버|Denver
    America/Detroit|디트로이트|Detroit
    America/Dominica|도미니카|Dominica
    America/Edmonton|에드먼턴|Edmonton
    America/Eirunepe|아이루네페|Eirunepé
    America/El_Salvador|엘살바도르|El Salvador
    America/Ensenada|티후아나|Tijuana
    America/Fort_Nelson|포트 넬슨|Fort Nelson
    America/Fortaleza|포르탈레자|Fortaleza
    America/Glace_Bay|글라스베이|Glace Bay
    America/Godthab|고드호프|Nuuk
    America/Goose_Bay|구즈베이|Goose Bay
    America/Grand_Turk|그랜드 터크|Grand Turk
    America/Grenada|그레나다|Grenada
    America/Guadeloupe|과들루프|Guadeloupe
    America/Guatemala|과테말라|Guatemala
    America/Guayaquil|과야킬|Guayaquil
    America/Guyana|가이아나|Guyana
    America/Halifax|핼리팩스|Halifax
    America/Havana|하바나|Havana
    America/Hermosillo|에르모시요|Hermosillo
    America/Indiana/Indianapolis|인디애나폴리스|Indianapolis
    America/Indiana/Knox|인디애나주, 녹스|Knox, Indiana
    America/Indiana/Marengo|인디애나주, 머렝고|Marengo, Indiana
    America/Indiana/Petersburg|인디애나주, 피츠버그|Petersburg, Indiana
    America/Indiana/Tell_City|인디애나주, 텔시티|Tell City, Indiana
    America/Indiana/Vevay|인디애나주, 비비|Vevay, Indiana
    America/Indiana/Vincennes|인디애나주, 빈센스|Vincennes, Indiana
    America/Indiana/Winamac|인디애나주, 위너맥|Winamac, Indiana
    America/Inuvik|이누빅|Inuvik
    America/Iqaluit|이칼루이트|Iqaluit
    America/Jamaica|자메이카|Jamaica
    America/Juneau|주노|Juneau
    America/Kentucky/Louisville|루이빌|Louisville
    America/Kentucky/Monticello|켄터키주, 몬티첼로|Monticello, Kentucky
    America/Kralendijk|크라렌디즈크|Kralendijk
    America/La_Paz|라파스|La Paz
    America/Lima|리마|Lima
    America/Los_Angeles|로스앤젤레스|Los Angeles
    America/Lower_Princes|로워 프린스 쿼터|Lower Prince’s Quarter
    America/Maceio|마세이오|Maceió
    America/Managua|마나과|Managua
    America/Manaus|마나우스|Manaus
    America/Marigot|마리곳|Marigot
    America/Martinique|마티니크|Martinique
    America/Matamoros|마타모로스|Matamoros
    America/Mazatlan|마사틀란|Mazatlán
    America/Menominee|메노미니|Menominee
    America/Merida|메리다|Mérida
    America/Metlakatla|메틀라카틀라|Metlakatla
    America/Mexico_City|멕시코 시티|Mexico City
    America/Miquelon|미클롱|Saint-Pierre
    America/Moncton|몽턴|Moncton
    America/Monterrey|몬테레이|Monterrey
    America/Montevideo|몬테비데오|Montevideo
    America/Montreal|토론토|Toronto
    America/Montserrat|몬세라트|Montserrat
    America/Nassau|나소|Nassau
    America/New_York|뉴욕|New York
    America/Nipigon|토론토|Toronto
    America/Nome|놈|Nome
    America/Noronha|노롱야|Fernando de Noronha
    America/North_Dakota/Beulah|노스다코타주, 베라|Beulah, North Dakota
    America/North_Dakota/Center|중부, 노스다코타|Center, North Dakota
    America/North_Dakota/New_Salem|노스다코타주, 뉴살렘|New Salem, North Dakota
    America/Nuuk|고드호프|Nuuk
    America/Ojinaga|오히나가|Ojinaga
    America/Panama|파나마|Panama
    America/Pangnirtung|이칼루이트|Iqaluit
    America/Paramaribo|파라마리보|Paramaribo
    America/Phoenix|피닉스|Phoenix
    America/Port-au-Prince|포르토프랭스|Port-au-Prince
    America/Port_of_Spain|포트오브스페인|Port of Spain
    America/Porto_Acre|히우 브랑쿠|Rio Branco
    America/Porto_Velho|포르토벨료|Porto Velho
    America/Puerto_Rico|푸에르토리코|Puerto Rico
    America/Punta_Arenas|푼타아레나스|Punta Arenas
    America/Rainy_River|위니펙|Winnipeg
    America/Rankin_Inlet|랭킹 인렛|Rankin Inlet
    America/Recife|레시페|Recife
    America/Regina|리자이나|Regina
    America/Resolute|리졸루트|Resolute
    America/Rio_Branco|히우 브랑쿠|Rio Branco
    America/Santa_Isabel|티후아나|Tijuana
    America/Santarem|산타렘|Santarém
    America/Santiago|산티아고|Santiago
    America/Santo_Domingo|산토도밍고|Santo Domingo
    America/Sao_Paulo|상파울루|São Paulo
    America/Scoresbysund|스코레스바이선드|Ittoqqortoormiit
    America/Shiprock|덴버|Denver
    America/Sitka|싯카|Sitka
    America/St_Barthelemy|생바르텔레미|St. Barthélemy
    America/St_Johns|세인트존스|St. John’s
    America/St_Kitts|세인트키츠|St. Kitts
    America/St_Lucia|세인트루시아|St. Lucia
    America/St_Thomas|세인트토마스|St. Thomas
    America/St_Vincent|세인트빈센트|St. Vincent
    America/Swift_Current|스위프트커런트|Swift Current
    America/Tegucigalpa|테구시갈파|Tegucigalpa
    America/Thule|툴레|Thule
    America/Thunder_Bay|토론토|Toronto
    America/Tijuana|티후아나|Tijuana
    America/Toronto|토론토|Toronto
    America/Tortola|토르톨라|Tortola
    America/Vancouver|벤쿠버|Vancouver
    America/Virgin|세인트토마스|St. Thomas
    America/Whitehorse|화이트호스|Whitehorse
    America/Winnipeg|위니펙|Winnipeg
    America/Yakutat|야쿠타트|Yakutat
    America/Yellowknife|에드먼턴|Edmonton
    Antarctica/Casey|케이시|Casey Station
    Antarctica/Davis|데이비스|Davis
    Antarctica/DumontDUrville|뒤몽 뒤르빌|Dumont d’Urville Station
    Antarctica/Macquarie|맥쿼리|Macquarie Island
    Antarctica/Mawson|모슨|Mawson Station
    Antarctica/McMurdo|맥머도|McMurdo Station
    Antarctica/Palmer|파머|Palmer Land
    Antarctica/Rothera|로데라|Rothera Station
    Antarctica/South_Pole|맥머도|McMurdo Station
    Antarctica/Syowa|쇼와|Showa Station
    Antarctica/Troll|트롤|Troll Station
    Antarctica/Vostok|보스토크|Vostok Station
    Arctic/Longyearbyen|롱이어비엔|Longyearbyen
    Asia/Aden|아덴|Aden
    Asia/Almaty|알마티|Almaty
    Asia/Amman|암만|Amman
    Asia/Anadyr|아나디리|Anadyr
    Asia/Aqtau|아크타우|Aktau
    Asia/Aqtobe|악토브|Aqtobe
    Asia/Ashgabat|아슈하바트|Ashgabat
    Asia/Atyrau|아티라우|Atyrau
    Asia/Baghdad|바그다드|Baghdad
    Asia/Bahrain|바레인|Bahrain
    Asia/Baku|바쿠|Baku
    Asia/Bangkok|방콕|Bangkok
    Asia/Barnaul|바르나울|Barnaul
    Asia/Beirut|베이루트|Beirut
    Asia/Bishkek|비슈케크|Bishkek
    Asia/Brunei|브루나이|Brunei
    Asia/Calcutta|콜카타|Kolkata
    Asia/Chita|치타|Chita
    Asia/Choibalsan|울란바토르|Ulaanbaatar
    Asia/Chongqing|상하이|Shanghai
    Asia/Colombo|콜롬보|Colombo
    Asia/Damascus|다마스쿠스|Damascus
    Asia/Dhaka|다카|Dhaka
    Asia/Dili|딜리|Dili
    Asia/Dubai|두바이|Dubai
    Asia/Dushanbe|두샨베|Dushanbe
    Asia/Famagusta|파마구스타|Famagusta
    Asia/Gaza|가자|Gaza
    Asia/Harbin|상하이|Shanghai
    Asia/Hebron|헤브론|Hebron
    Asia/Ho_Chi_Minh|사이공|Ho Chi Minh City
    Asia/Hong_Kong|홍콩|Hong Kong
    Asia/Hovd|호브드|Khovd
    Asia/Irkutsk|이르쿠츠크|Irkutsk
    Asia/Istanbul|이스탄불|Istanbul
    Asia/Jakarta|자카르타|Jakarta
    Asia/Jayapura|자야푸라|Jayapura
    Asia/Jerusalem|예루살렘|Jerusalem
    Asia/Kabul|카불|Kabul
    Asia/Kamchatka|캄차카|Kamchatka
    Asia/Karachi|카라치|Karachi
    Asia/Kashgar|우루무치|Ürümqi
    Asia/Kathmandu|카트만두|Kathmandu
    Asia/Katmandu|카트만두|Kathmandu
    Asia/Khandyga|한디가|Khandyga
    Asia/Kolkata|콜카타|Kolkata
    Asia/Krasnoyarsk|크라스노야르스크|Krasnoyarsk
    Asia/Kuala_Lumpur|쿠알라룸푸르|Kuala Lumpur
    Asia/Kuching|쿠칭|Kuching
    Asia/Kuwait|쿠웨이트|Kuwait
    Asia/Macau|마카오|Macao
    Asia/Magadan|마가단|Magadan
    Asia/Makassar|마카사르|Makassar
    Asia/Manila|마닐라|Manila
    Asia/Muscat|무스카트|Muscat
    Asia/Nicosia|니코시아|Nicosia
    Asia/Novokuznetsk|노보쿠즈네츠크|Novokuznetsk
    Asia/Novosibirsk|노보시비르스크|Novosibirsk
    Asia/Omsk|옴스크|Omsk
    Asia/Oral|오랄|Oral
    Asia/Phnom_Penh|프놈펜|Phnom Penh
    Asia/Pontianak|폰티아나크|Pontianak
    Asia/Pyongyang|평양|Pyongyang
    Asia/Qatar|카타르|Qatar
    Asia/Qostanay|코스타나이|Kostanay
    Asia/Qyzylorda|키질로르다|Kyzylorda
    Asia/Rangoon|랑군|Yangon
    Asia/Riyadh|리야드|Riyadh
    Asia/Sakhalin|사할린|Sakhalin
    Asia/Samarkand|사마르칸트|Samarkand
    Asia/Seoul|서울|Seoul
    Asia/Shanghai|상하이|Shanghai
    Asia/Singapore|싱가포르|Singapore
    Asia/Srednekolymsk|스레드네콜림스크|Srednekolymsk
    Asia/Taipei|타이베이|Taipei
    Asia/Tashkent|타슈켄트|Tashkent
    Asia/Tbilisi|트빌리시|Tbilisi
    Asia/Tehran|테헤란|Tehran
    Asia/Tel_Aviv|예루살렘|Jerusalem
    Asia/Thimphu|팀부|Thimphu
    Asia/Tokyo|도쿄|Tokyo
    Asia/Tomsk|톰스크|Tomsk
    Asia/Ulaanbaatar|울란바토르|Ulaanbaatar
    Asia/Urumqi|우루무치|Ürümqi
    Asia/Ust-Nera|우스티네라|Ust-Nera
    Asia/Vientiane|비엔티안|Vientiane
    Asia/Vladivostok|블라디보스토크|Vladivostok
    Asia/Yakutsk|야쿠츠크|Yakutsk
    Asia/Yangon|랑군|Yangon
    Asia/Yekaterinburg|예카테린부르크|Yekaterinburg
    Asia/Yerevan|예레반|Yerevan
    Atlantic/Azores|아조레스|Azores
    Atlantic/Bermuda|버뮤다|Bermuda
    Atlantic/Canary|카나리아 제도|Canaries
    Atlantic/Cape_Verde|카보 베르데|Cape Verde
    Atlantic/Faroe|페로 제도|Faroes
    Atlantic/Jan_Mayen|롱이어비엔|Longyearbyen
    Atlantic/Madeira|마데이라|Madeira
    Atlantic/Reykjavik|레이캬비크|Reykjavik
    Atlantic/South_Georgia|사우스조지아|South Georgia
    Atlantic/St_Helena|세인트 헬레나|St. Helena
    Atlantic/Stanley|스탠리|Stanley
    Australia/Adelaide|애들레이드|Adelaide
    Australia/Brisbane|브리스베인|Brisbane
    Australia/Broken_Hill|브로컨힐|Broken Hill
    Australia/Canberra|시드니|Sydney
    Australia/Currie|호바트|Hobart
    Australia/Darwin|다윈|Darwin
    Australia/Eucla|유클라|Eucla
    Australia/Hobart|호바트|Hobart
    Australia/Lindeman|린데만|Lindeman
    Australia/Lord_Howe|로드 하우|Lord Howe Island
    Australia/Melbourne|멜버른|Melbourne
    Australia/Perth|퍼스|Perth
    Australia/Sydney|시드니|Sydney
    Australia/Yancowinna|브로컨힐|Broken Hill
    BST|다카|Dhaka
    CAT|마푸토|Maputo
    CST|시카고|Chicago
    EAT|나이로비|Nairobi
    Europe/Amsterdam|암스테르담|Amsterdam
    Europe/Andorra|안도라|Andorra
    Europe/Astrakhan|아스트라한|Astrakhan
    Europe/Athens|아테네|Athens
    Europe/Belfast|런던|London
    Europe/Belgrade|베오그라드|Belgrade
    Europe/Berlin|베를린|Berlin
    Europe/Bratislava|브라티슬라바|Bratislava
    Europe/Brussels|브뤼셀|Brussels
    Europe/Bucharest|부쿠레슈티|Bucharest
    Europe/Budapest|부다페스트|Budapest
    Europe/Busingen|뷔지겐|Büsingen
    Europe/Chisinau|키시나우|Chișinău
    Europe/Copenhagen|코펜하겐|Copenhagen
    Europe/Dublin|더블린|Dublin
    Europe/Gibraltar|지브롤터|Gibraltar
    Europe/Guernsey|건지|Guernsey
    Europe/Helsinki|헬싱키|Helsinki
    Europe/Isle_of_Man|맨섬|Isle of Man
    Europe/Istanbul|이스탄불|Istanbul
    Europe/Jersey|저지|Jersey
    Europe/Kaliningrad|칼리닌그라드|Kaliningrad
    Europe/Kiev|키예프|Kyiv
    Europe/Kirov|키로프|Kirov
    Europe/Kyiv|키예프|Kyiv
    Europe/Lisbon|리스본|Lisbon
    Europe/Ljubljana|류블랴나|Ljubljana
    Europe/London|런던|London
    Europe/Luxembourg|룩셈부르크|Luxembourg
    Europe/Madrid|마드리드|Madrid
    Europe/Malta|몰타|Malta
    Europe/Mariehamn|마리에함|Mariehamn
    Europe/Minsk|민스크|Minsk
    Europe/Monaco|모나코|Monaco
    Europe/Moscow|모스크바|Moscow
    Europe/Nicosia|니코시아|Nicosia
    Europe/Oslo|오슬로|Oslo
    Europe/Paris|파리|Paris
    Europe/Podgorica|포드고리차|Podgorica
    Europe/Prague|프라하|Prague
    Europe/Riga|리가|Riga
    Europe/Rome|로마|Rome
    Europe/Samara|사마라|Samara
    Europe/San_Marino|산마리노|San Marino
    Europe/Sarajevo|사라예보|Sarajevo
    Europe/Saratov|사라토프|Saratov
    Europe/Simferopol|심페로폴|Simferopol
    Europe/Skopje|스코페|Skopje
    Europe/Sofia|소피아|Sofia
    Europe/Stockholm|스톡홀름|Stockholm
    Europe/Tallinn|탈린|Tallinn
    Europe/Tirane|티라나|Tirana
    Europe/Tiraspol|키시나우|Chișinău
    Europe/Ulyanovsk|울리야노프스크|Ulyanovsk
    Europe/Uzhgorod|키예프|Kyiv
    Europe/Vaduz|파두츠|Vaduz
    Europe/Vatican|바티칸|Vatican
    Europe/Vienna|비엔나|Vienna
    Europe/Vilnius|빌니우스|Vilnius
    Europe/Volgograd|볼고그라트|Volgograd
    Europe/Warsaw|바르샤바|Warsaw
    Europe/Zagreb|자그레브|Zagreb
    Europe/Zaporozhye|키예프|Kyiv
    Europe/Zurich|취리히|Zurich
    IST|콜카타|Kolkata
    Indian/Antananarivo|안타나나리보|Antananarivo
    Indian/Chagos|차고스|Chagos Archipelago
    Indian/Christmas|크리스마스|Christmas Island
    Indian/Cocos|코코스|Cocos Islands
    Indian/Comoro|코모로|Comoros
    Indian/Kerguelen|케르켈렌|Kerguelen Islands
    Indian/Mahe|마헤|Mahé
    Indian/Maldives|몰디브|Maldives
    Indian/Mauritius|모리셔스|Mauritius
    Indian/Mayotte|메요트|Mayotte
    Indian/Reunion|레위니옹|Réunion
    JST|도쿄|Tokyo
    NST|오클랜드|Auckland
    PST|로스앤젤레스|Los Angeles
    Pacific/Apia|아피아|Apia
    Pacific/Auckland|오클랜드|Auckland
    Pacific/Bougainville|부갱빌|Bougainville
    Pacific/Chatham|채텀|Chatham Islands
    Pacific/Chuuk|트루크|Chuuk
    Pacific/Easter|이스터 섬|Easter Island
    Pacific/Efate|에파테|Efate
    Pacific/Enderbury|칸톤|Canton Island
    Pacific/Fakaofo|파카오푸|Fakaofo
    Pacific/Fiji|피지|Fiji
    Pacific/Funafuti|푸나푸티|Funafuti
    Pacific/Galapagos|갈라파고스|Galápagos Islands
    Pacific/Gambier|감비어|Gambier
    Pacific/Guadalcanal|과달카날|Guadalcanal
    Pacific/Guam|괌|Guam
    Pacific/Honolulu|호놀룰루|Honolulu
    Pacific/Johnston|호놀룰루|Honolulu
    Pacific/Kanton|칸톤|Canton Island
    Pacific/Kiritimati|키리티마티|Kiritimati
    Pacific/Kosrae|코스레|Kosrae
    Pacific/Kwajalein|콰잘렌|Kwajalein Atoll
    Pacific/Majuro|마주로|Majuro
    Pacific/Marquesas|마퀘사스|Marquesas Islands
    Pacific/Midway|미드웨이|Midway Atoll
    Pacific/Nauru|나우루|Nauru
    Pacific/Niue|니우에|Niue
    Pacific/Norfolk|노퍽|Norfolk Island
    Pacific/Noumea|누메아|Nouméa
    Pacific/Pago_Pago|파고파고|Pago Pago
    Pacific/Palau|팔라우|Palau
    Pacific/Pitcairn|핏케언|Pitcairn Islands
    Pacific/Pohnpei|포나페|Pohnpei
    Pacific/Ponape|포나페|Pohnpei
    Pacific/Port_Moresby|포트모르즈비|Port Moresby
    Pacific/Rarotonga|라로통가|Rarotonga
    Pacific/Saipan|사이판|Saipan
    Pacific/Samoa|파고파고|Pago Pago
    Pacific/Tahiti|타히티|Tahiti
    Pacific/Tarawa|타라와|Tarawa
    Pacific/Tongatapu|통가타푸|Tongatapu
    Pacific/Truk|트루크|Chuuk
    Pacific/Wake|웨이크|Wake Island
    Pacific/Wallis|월리스|Wallis & Futuna
    Pacific/Yap|트루크|Chuuk
    """
}
