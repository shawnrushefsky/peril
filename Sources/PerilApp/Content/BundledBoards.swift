import Foundation

public enum BundledBoards {
    public static func all() -> [GameBoard] {
        [openingNightBoard(), championsNightBoard()]
    }

    // MARK: - Game 1: Opening Night (Full 61-Clue Classic Game)

    public static func openingNightBoard() -> GameBoard {
        let single: [TriviaCategory] = [
            TriviaCategory(
                id: "s1-capitals",
                title: "WORLD CAPITALS",
                clues: [
                    Clue(value: 200, prompt: "The Eiffel Tower and the Louvre Museum are iconic landmarks in this European capital.", answer: "Paris", acceptableAnswers: ["Paris, France"]),
                    Clue(value: 400, prompt: "Known as Edo until 1868, this metropolis is the world's most populous metropolitan area.", answer: "Tokyo", acceptableAnswers: ["Tokyo, Japan"]),
                    Clue(value: 600, prompt: "This planned South American capital shaped like an airplane replaced Rio de Janeiro in 1960.", answer: "Brasilia", acceptableAnswers: ["Brasília"]),
                    Clue(value: 800, prompt: "Sitting at over 9,300 feet in the Andes, this Ecuadorian capital is one of the highest on Earth.", answer: "Quito"),
                    Clue(value: 1000, prompt: "Sitting at 64 degrees north latitude, this geothermal-heated island city is the world's northernmost capital of a sovereign state.", answer: "Reykjavik", acceptableAnswers: ["Reykjavík"])
                ]
            ),
            TriviaCategory(
                id: "s1-science",
                title: "ELEMENTARY SCIENCE",
                clues: [
                    Clue(value: 200, prompt: "With the chemical symbol Au, this precious metal has been prized for jewelry and currency for millennia.", answer: "Gold"),
                    Clue(value: 400, prompt: "These cellular powerhouses generate most of the cell's supply of ATP.", answer: "Mitochondria", acceptableAnswers: ["Mitochondrion"]),
                    Clue(value: 600, prompt: "Named for a Danish physicist, this model of the atom depicts electrons orbiting the nucleus in quantized shells.", answer: "The Bohr model", acceptableAnswers: ["Bohr", "Niels Bohr", "Bohr model"]),
                    Clue(value: 800, prompt: "This phenomenon causes the pitch of an ambulance siren to sound higher as it approaches and lower as it recedes.", answer: "The Doppler effect", acceptableAnswers: ["Doppler shift", "Doppler"], isDailyDouble: true),
                    Clue(value: 1000, prompt: "At minus 40 degrees, these two common temperature scales read the exact same numerical value.", answer: "Celsius and Fahrenheit", acceptableAnswers: ["Fahrenheit and Celsius", "Centigrade and Fahrenheit"])
                ]
            ),
            TriviaCategory(
                id: "s1-cinema",
                title: "SILVER SCREEN CLASSICS",
                clues: [
                    Clue(value: 200, prompt: "In this 1993 Steven Spielberg blockbuster, billionaire John Hammond builds a theme park populated by cloned dinosaurs.", answer: "Jurassic Park"),
                    Clue(value: 400, prompt: "\"Here's looking at you, kid\" is famously spoken by Humphrey Bogart in this 1942 wartime romance.", answer: "Casablanca"),
                    Clue(value: 600, prompt: "Bong Joon-ho made Oscar history when this 2019 South Korean thriller became the first non-English language film to win Best Picture.", answer: "Parasite"),
                    Clue(value: 800, prompt: "Orson Welles directed and starred in this 1941 masterpiece centered on the mystery of a dying man's last word, \"Rosebud\".", answer: "Citizen Kane"),
                    Clue(value: 1000, prompt: "Stanley Kubrick's 1968 sci-fi epic features the calm but deadly onboard computer known by this three-letter and four-digit name.", answer: "HAL 9000", acceptableAnswers: ["HAL", "HAL nine thousand"])
                ]
            ),
            TriviaCategory(
                id: "s1-food",
                title: "CULINARY DELIGHTS",
                clues: [
                    Clue(value: 200, prompt: "Traditional pesto alla Genovese blends pine nuts, garlic, Parmesan, olive oil, and this fragrant green herb.", answer: "Basil", acceptableAnswers: ["Sweet basil"]),
                    Clue(value: 400, prompt: "This Japanese dish of vinegared rice paired with raw fish takes its name from the sour rice, not the fish.", answer: "Sushi"),
                    Clue(value: 600, prompt: "Harvested by hand from the stigmas of the Crocus sativus flower, this is the world's most expensive spice by weight.", answer: "Saffron"),
                    Clue(value: 800, prompt: "French for \"under vacuum\", this cooking method seals food in a bag and cooks it in a precisely controlled water bath.", answer: "Sous vide", acceptableAnswers: ["Sous-vide"]),
                    Clue(value: 1000, prompt: "This chemical reaction between amino acids and reducing sugars gives seared steaks and toasted bread their browned crust and savory flavor.", answer: "The Maillard reaction", acceptableAnswers: ["Maillard"])
                ]
            ),
            TriviaCategory(
                id: "s1-tech",
                title: "SILICON & CODE",
                clues: [
                    Clue(value: 200, prompt: "In web addresses, the acronym HTTP stands for this four-word protocol.", answer: "Hypertext Transfer Protocol"),
                    Clue(value: 400, prompt: "Created by Guido van Rossum and named after a British comedy troupe, this programming language emphasizes readable indentation.", answer: "Python"),
                    Clue(value: 600, prompt: "This British mathematician broke the Enigma cipher at Bletchley Park and proposed a famous test for machine intelligence.", answer: "Alan Turing", acceptableAnswers: ["Turing"]),
                    Clue(value: 800, prompt: "In 1965, this Intel co-founder observed that the number of transistors on a microchip doubles roughly every two years.", answer: "Gordon Moore", acceptableAnswers: ["Moore", "Moore's Law"]),
                    Clue(value: 1000, prompt: "This 19th-century mathematician wrote the first published algorithm intended for Charles Babbage's Analytical Engine.", answer: "Ada Lovelace", acceptableAnswers: ["Lovelace", "Augusta Ada King"])
                ]
            ),
            TriviaCategory(
                id: "s1-wordplay",
                title: "\"PER\"-FECT WORDS",
                subtitle: "Each correct response begins with the letters P, E, R.",
                clues: [
                    Clue(value: 200, prompt: "An optical instrument used in submarines to see above the water's surface.", answer: "A periscope", acceptableAnswers: ["Periscope"]),
                    Clue(value: 400, prompt: "The total distance around the outer boundary of a two-dimensional shape.", answer: "Perimeter", acceptableAnswers: ["The perimeter"]),
                    Clue(value: 600, prompt: "The crime of intentionally lying under oath in a court of law.", answer: "Perjury"),
                    Clue(value: 800, prompt: "Lasting forever, or a garden plant that returns year after year without needing to be replanted.", answer: "Perennial"),
                    Clue(value: 1000, prompt: "A synonym for \"very perceptive\" or \"keenly insightful\", derived from Latin for \"seeing through\".", answer: "Perspicacious")
                ]
            )
        ]

        let doubleRound: [TriviaCategory] = [
            TriviaCategory(
                id: "d1-history",
                title: "TURNING POINTS IN HISTORY",
                clues: [
                    Clue(value: 400, prompt: "Signed by King John at Runnymede in 1215, this English charter limited royal power and established rule of law.", answer: "The Magna Carta", acceptableAnswers: ["Magna Carta"]),
                    Clue(value: 800, prompt: "In 1440, this German goldsmith introduced movable-type printing to Europe, sparking a revolution in literacy.", answer: "Johannes Gutenberg", acceptableAnswers: ["Gutenberg"]),
                    Clue(value: 1200, prompt: "This 1799 discovery in Egypt featured the same decree in three scripts, unlocking the translation of hieroglyphics.", answer: "The Rosetta Stone", acceptableAnswers: ["Rosetta Stone"], isDailyDouble: true),
                    Clue(value: 1600, prompt: "In 1803, the United States doubled its territory by acquiring 828,000 square miles from France in this transaction.", answer: "The Louisiana Purchase", acceptableAnswers: ["Louisiana Purchase"]),
                    Clue(value: 2000, prompt: "The 1648 Peace of Westphalia ended this devastating European religious conflict.", answer: "The Thirty Years' War", acceptableAnswers: ["Thirty Years War"])
                ]
            ),
            TriviaCategory(
                id: "d1-literature",
                title: "PAGE TURNERS",
                clues: [
                    Clue(value: 400, prompt: "\"Call me Ishmael\" is the iconic opening sentence of this 1851 Herman Melville novel.", answer: "Moby-Dick", acceptableAnswers: ["Moby Dick"]),
                    Clue(value: 800, prompt: "George Orwell introduced concepts like Big Brother, Thoughtcrime, and Newspeak in this 1949 dystopian novel.", answer: "1984", acceptableAnswers: ["Nineteen Eighty-Four"]),
                    Clue(value: 1200, prompt: "This Colombian Nobel laureate chronicled seven generations of the Buendia family in \"One Hundred Years of Solitude\".", answer: "Gabriel Garcia Marquez", acceptableAnswers: ["García Márquez", "Marquez"]),
                    Clue(value: 1600, prompt: "Mary Shelley conceived this Gothic classic during a stormy 1816 summer near Lake Geneva with Percy Shelley and Lord Byron.", answer: "Frankenstein", acceptableAnswers: ["Frankenstein; or, The Modern Prometheus"]),
                    Clue(value: 2000, prompt: "James Joyce's modernist landmark \"Ulysses\" unfolds over a single day, June 16, 1904, in this Irish city.", answer: "Dublin")
                ]
            ),
            TriviaCategory(
                id: "d1-space",
                title: "BEYOND THE ATMOSPHERE",
                clues: [
                    Clue(
                        value: 400,
                        prompt: "Seen here, Olympus Mons, the tallest volcano in our solar system, towers over this reddish planet.",
                        answer: "Mars",
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Mars")
                    ),
                    Clue(value: 800, prompt: "Launched on Christmas Day 2021, this infrared space telescope orbits the Sun at the second Lagrange point.", answer: "The James Webb Space Telescope", acceptableAnswers: ["James Webb", "JWST"]),
                    Clue(value: 1200, prompt: "This largest moon of Saturn is the only moon in the solar system known to have a dense atmosphere and liquid lakes on its surface.", answer: "Titan"),
                    Clue(value: 1600, prompt: "In 2012, this NASA probe launched in 1977 became the first human-made object to enter interstellar space.", answer: "Voyager 1", acceptableAnswers: ["Voyager One"]),
                    Clue(value: 2000, prompt: "Named for an Indian-American astrophysicist, this limit of about 1.4 solar masses is the maximum mass of a stable white dwarf star.", answer: "The Chandrasekhar limit", acceptableAnswers: ["Chandrasekhar"])
                ]
            ),
            TriviaCategory(
                id: "d1-music",
                title: "MAESTROS & MELODIES",
                clues: [
                    Clue(
                        value: 400,
                        prompt: "Listen to this stirring theme from the Ninth Symphony—completed despite losing his hearing by this German composer.",
                        answer: "Ludwig van Beethoven",
                        acceptableAnswers: ["Beethoven"],
                        media: ClueMedia(
                            kind: .audio,
                            caption: "LISTEN TO THIS",
                            melodyNotes: "E4:0.34,E4:0.34,F4:0.34,G4:0.34,G4:0.34,F4:0.34,E4:0.34,D4:0.34,C4:0.34,C4:0.34,D4:0.34,E4:0.34,E4:0.50,D4:0.18,D4:0.65",
                            melodyInstrument: "strings"
                        )
                    ),
                    Clue(value: 800, prompt: "This 1969 Beatles album cover famously shows the Fab Four walking single-file across a London zebra crossing.", answer: "Abbey Road"),
                    Clue(value: 1200, prompt: "Miles Davis's 1959 landmark album \"Kind of Blue\" is one of the best-selling records in this musical genre.", answer: "Jazz"),
                    Clue(
                        value: 1600,
                        prompt: "Listen to this bright 1720s violin concerto opening from Antonio Vivaldi's beloved four-part masterpiece.",
                        answer: "The Four Seasons",
                        acceptableAnswers: ["Four Seasons", "Spring"],
                        media: ClueMedia(
                            kind: .audio,
                            caption: "LISTEN TO THIS",
                            melodyNotes: "E5:0.26,G#5:0.26,G#5:0.26,G#5:0.26,F#5:0.14,E5:0.14,B5:0.58,B5:0.14,A5:0.14,G#5:0.26,G#5:0.26,G#5:0.26,F#5:0.14,E5:0.14,B5:0.62",
                            melodyInstrument: "strings"
                        )
                    ),
                    Clue(value: 2000, prompt: "This Russian composer's 1913 ballet \"The Rite of Spring\" sparked a legendary uproar at its Paris premiere.", answer: "Igor Stravinsky", acceptableAnswers: ["Stravinsky"])
                ]
            ),
            TriviaCategory(
                id: "d1-myth",
                title: "MYTHS & LEGENDS",
                clues: [
                    Clue(value: 400, prompt: "In Greek mythology, this winged horse sprang from the blood of Medusa.", answer: "Pegasus"),
                    Clue(value: 800, prompt: "In Norse mythology, Thor wields this mighty hammer forged by the dwarves Brokkr and Sindri.", answer: "Mjolnir", acceptableAnswers: ["Mjölnir"]),
                    Clue(value: 1200, prompt: "Warned by his father Daedalus not to fly too close to the sun, this Greek figure melted his wax wings and fell into the sea.", answer: "Icarus"),
                    Clue(value: 1600, prompt: "In Egyptian mythology, this jackal-headed god weighed the hearts of the dead against the feather of Ma'at.", answer: "Anubis", isDailyDouble: true),
                    Clue(value: 2000, prompt: "In Norse cosmology, this immense sacred ash tree connects the nine worlds, including Asgard and Midgard.", answer: "Yggdrasil")
                ]
            ),
            TriviaCategory(
                id: "d1-art",
                title: "CANVAS & CHISEL",
                clues: [
                    Clue(
                        value: 400,
                        prompt: "Seen here, Vincent van Gogh painted this swirling nocturnal village scene from his asylum window in Saint-Remy in 1889.",
                        answer: "The Starry Night",
                        acceptableAnswers: ["Starry Night"],
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "The Starry Night")
                    ),
                    Clue(value: 800, prompt: "Between 1508 and 1512, Michelangelo painted the ceiling of this Vatican chapel.", answer: "The Sistine Chapel", acceptableAnswers: ["Sistine Chapel"]),
                    Clue(value: 1200, prompt: "Melting pocket watches drape over a barren landscape in this 1931 surrealist painting by Salvador Dali.", answer: "The Persistence of Memory", acceptableAnswers: ["Persistence of Memory"]),
                    Clue(
                        value: 1600,
                        prompt: "Pictured here, Katsushika Hokusai created this iconic woodblock print featuring Mount Fuji framed by a towering crest of ocean spray.",
                        answer: "The Great Wave off Kanagawa",
                        acceptableAnswers: ["The Great Wave", "Great Wave off Kanagawa"],
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "The Great Wave off Kanagawa")
                    ),
                    Clue(
                        value: 2000,
                        prompt: "Seen here, Johannes Vermeer's 1665 tronie painting of a young woman in an exotic turban is often called the \"Mona Lisa of the North\".",
                        answer: "Girl with a Pearl Earring",
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Girl with a Pearl Earring")
                    )
                ]
            )
        ]

        let finalClue = FinalClue(
            category: "FAMOUS INVENTIONS",
            prompt: "Patented in 1876 just hours ahead of Elisha Gray's caveat, this device's first intelligible sentence summoned an assistant named Thomas Watson.",
            answer: "The telephone",
            acceptableAnswers: ["Telephone", "Alexander Graham Bell's telephone"]
        )

        return GameBoard(
            id: "bundled-opening-night",
            title: "Opening Night Classic",
            description: "A balanced 61-clue homage spanning capitals, science, cinema, history, literature, space, and art.",
            difficulty: "Classic",
            isBundled: true,
            singleRound: single,
            doubleRound: doubleRound,
            finalClue: finalClue
        )
    }

    // MARK: - Game 2: Living Room Showdown (Full 61-Clue Pop Culture, Nature & Clever Wordplay)

    public static func championsNightBoard() -> GameBoard {
        let single: [TriviaCategory] = [
            TriviaCategory(
                id: "s2-nature",
                title: "WILD KINGDOM",
                clues: [
                    Clue(value: 200, prompt: "The fastest land mammal on Earth, it can accelerate from 0 to 60 miles per hour in about three seconds.", answer: "The cheetah", acceptableAnswers: ["Cheetah"]),
                    Clue(value: 400, prompt: "This Australian marsupial's diet consists almost exclusively of eucalyptus leaves.", answer: "The koala", acceptableAnswers: ["Koala", "Koala bear"]),
                    Clue(value: 600, prompt: "This eight-armed cephalopod has three hearts, blue copper-based blood, and remarkable camouflage abilities.", answer: "The octopus", acceptableAnswers: ["Octopus"]),
                    Clue(value: 800, prompt: "A collective noun for a group of crows is famously known as this ominous word.", answer: "A murder", acceptableAnswers: ["Murder"]),
                    Clue(
                        value: 1000,
                        prompt: "Seen here, this egg-laying mammal native to eastern Australia detects underwater prey using electroreception in its duck-like bill.",
                        answer: "The platypus",
                        acceptableAnswers: ["Platypus", "Duck-billed platypus"],
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Platypus")
                    )
                ]
            ),
            TriviaCategory(
                id: "s2-usgeo",
                title: "AMERICAN LANDMARKS",
                clues: [
                    Clue(
                        value: 200,
                        prompt: "Pictured here and completed in 1937, this Art Deco suspension bridge spans the entrance to San Francisco Bay in \"International Orange\".",
                        answer: "The Golden Gate Bridge",
                        acceptableAnswers: ["Golden Gate Bridge", "Golden Gate"],
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Golden Gate Bridge")
                    ),
                    Clue(value: 400, prompt: "Carved by the Colorado River, this Arizona gorge is roughly 277 miles long and over a mile deep.", answer: "The Grand Canyon", acceptableAnswers: ["Grand Canyon"]),
                    Clue(value: 600, prompt: "Designed by Eero Saarinen, this 630-foot stainless steel monument rises along the Mississippi River in St. Louis.", answer: "The Gateway Arch", acceptableAnswers: ["Gateway Arch", "St. Louis Arch"]),
                    Clue(value: 800, prompt: "Established in 1872 across Wyoming, Montana, and Idaho, this was the world's first national park.", answer: "Yellowstone", acceptableAnswers: ["Yellowstone National Park"], isDailyDouble: true),
                    Clue(
                        value: 1000,
                        prompt: "Seen here, this private residence built by Frank Lloyd Wright over a Pennsylvania waterfall in 1935 is a masterpiece of organic architecture.",
                        answer: "Fallingwater",
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Fallingwater")
                    )
                ]
            ),
            TriviaCategory(
                id: "s2-sports",
                title: "CHAMPIONSHIP MOMENTS",
                clues: [
                    Clue(value: 200, prompt: "The oldest tennis tournament in the world, it is played on grass courts in southwest London every summer.", answer: "Wimbledon"),
                    Clue(value: 400, prompt: "In basketball, scoring double digits in points, rebounds, and assists in a single game earns this statistical achievement.", answer: "A triple-double", acceptableAnswers: ["Triple double", "Triple-double"]),
                    Clue(value: 600, prompt: "Swimmer Michael Phelps won a record eight gold medals at this city's 2008 Summer Olympics.", answer: "Beijing"),
                    Clue(value: 800, prompt: "In 1980, the U.S. Olympic men's ice hockey team upset the Soviet Union in Lake Placid in a game known by this three-word nickname.", answer: "Miracle on Ice", acceptableAnswers: ["The Miracle on Ice"]),
                    Clue(value: 1000, prompt: "This horse became the first Triple Crown winner in 37 years when he swept the Kentucky Derby, Preakness, and Belmont in 2015.", answer: "American Pharoah")
                ]
            ),
            TriviaCategory(
                id: "s2-tv",
                title: "GOLDEN AGE OF TV",
                clues: [
                    Clue(value: 200, prompt: "Dunder Mifflin's Scranton branch is the workplace setting for the American adaptation of this mockumentary sitcom.", answer: "The Office"),
                    Clue(value: 400, prompt: "High school chemistry teacher Walter White adopts the alias \"Heisenberg\" in this acclaimed AMC drama.", answer: "Breaking Bad"),
                    Clue(value: 600, prompt: "Set in the fictional town of Hawkins, Indiana, this Netflix sci-fi hit pits kids against the Upside Down.", answer: "Stranger Things"),
                    Clue(value: 800, prompt: "Alex Trebek hosted more than 8,200 episodes of this iconic syndicated quiz show from 1984 to 2020.", answer: "Jeopardy!", acceptableAnswers: ["Jeopardy"]),
                    Clue(value: 1000, prompt: "David Simon's HBO crime drama examined Baltimore institutions—from drug corners to City Hall—across five seasons.", answer: "The Wire")
                ]
            ),
            TriviaCategory(
                id: "s2-inventions",
                title: "EVERYDAY ORIGINS",
                clues: [
                    Clue(value: 200, prompt: "Swiss engineer George de Mestral invented this hook-and-loop fastener in 1941 after examining burrs stuck to his dog's fur.", answer: "Velcro"),
                    Clue(value: 400, prompt: "3M scientist Spencer Silver accidentally created a weak adhesive that Arthur Fry later turned into these ubiquitous yellow squares.", answer: "Post-it Notes", acceptableAnswers: ["Post-its", "Sticky notes", "Post-it"]),
                    Clue(value: 600, prompt: "Percy Spencer noticed a chocolate bar melting in his pocket near a magnetron in 1945, leading to this kitchen appliance.", answer: "The microwave oven", acceptableAnswers: ["Microwave", "Microwave oven"]),
                    Clue(value: 800, prompt: "In 1928, Scottish bacteriologist Alexander Fleming noticed mold killing bacteria in a petri dish, discovering this first true antibiotic.", answer: "Penicillin"),
                    Clue(value: 1000, prompt: "Originally sold as a wallpaper cleaner in the 1930s, this colorful modeling compound became a beloved children's toy in 1956.", answer: "Play-Doh", acceptableAnswers: ["Playdoh"])
                ]
            ),
            TriviaCategory(
                id: "s2-phrases",
                title: "COMMON PHRASES",
                clues: [
                    Clue(value: 200, prompt: "Meaning to reveal a secret unintentionally, this three-word idiom involves legumes.", answer: "Spill the beans", acceptableAnswers: ["Spilling the beans"]),
                    Clue(value: 400, prompt: "From theatrical superstition, performers say this three-word phrase instead of \"good luck\".", answer: "Break a leg"),
                    Clue(value: 600, prompt: "To face a difficult or painful situation bravely is to \"bite\" this piece of ammunition.", answer: "The bullet", acceptableAnswers: ["Bite the bullet", "Bullet"]),
                    Clue(value: 800, prompt: "A rare occurrence happens \"once in a\" one of these colorful lunar events.", answer: "Blue moon", acceptableAnswers: ["Once in a blue moon"]),
                    Clue(value: 1000, prompt: "Derived from ancient Roman politics, passing a point of no return is called \"crossing\" this Italian river.", answer: "The Rubicon", acceptableAnswers: ["Crossing the Rubicon", "Rubicon"])
                ]
            )
        ]

        let fixedSingle = single

        let doubleRound: [TriviaCategory] = [
            TriviaCategory(
                id: "d2-world",
                title: "WONDERS OF THE WORLD",
                clues: [
                    Clue(
                        value: 400,
                        prompt: "Seen here, this ivory-white marble mausoleum along the Yamuna River in Agra was built by Mughal emperor Shah Jahan.",
                        answer: "The Taj Mahal",
                        acceptableAnswers: ["Taj Mahal"],
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Taj Mahal")
                    ),
                    Clue(
                        value: 800,
                        prompt: "Pictured here high in the Peruvian Andes, this 15th-century Inca citadel was brought to international attention by Hiram Bingham in 1911.",
                        answer: "Machu Picchu",
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Machu Picchu")
                    ),
                    Clue(
                        value: 1200,
                        prompt: "Seen here carved directly into rose-red sandstone cliffs in southern Jordan, this Nabataean archaeological city is famous for Al-Khazneh, the Treasury.",
                        answer: "Petra",
                        media: ClueMedia(kind: .photo, caption: "LOOK AT THE MONITOR", wikipediaTitle: "Petra")
                    ),
                    Clue(value: 1600, prompt: "This sprawling 12th-century temple complex in Cambodia is the largest religious monument in the world and appears on the nation's flag.", answer: "Angkor Wat", isDailyDouble: true),
                    Clue(value: 2000, prompt: "Of the Seven Wonders of the Ancient World, this Egyptian monument is the oldest and the only one still largely intact.", answer: "The Great Pyramid of Giza", acceptableAnswers: ["Great Pyramid", "Pyramids of Giza"])
                ]
            ),
            TriviaCategory(
                id: "d2-econ",
                title: "MONEY TALKS",
                clues: [
                    Clue(value: 400, prompt: "This European common currency debuted in accounting form in 1999 and as physical coins and banknotes in 2002.", answer: "The euro", acceptableAnswers: ["Euro"]),
                    Clue(value: 800, prompt: "Scottish philosopher Adam Smith introduced the metaphor of the \"invisible hand\" in this 1776 foundational economics treatise.", answer: "The Wealth of Nations", acceptableAnswers: ["Wealth of Nations"]),
                    Clue(value: 1200, prompt: "In 17th-century Holland, speculative mania drove the price of these imported flower bulbs to absurd heights before crashing in 1637.", answer: "Tulips", acceptableAnswers: ["Tulip bulbs", "Tulip mania"]),
                    Clue(value: 1600, prompt: "This macroeconomic term describes a stagnant economy plagued simultaneously by high inflation and high unemployment.", answer: "Stagflation"),
                    Clue(value: 2000, prompt: "Named for a Nobel-winning mathematician depicted in \"A Beautiful Mind\", this game-theory state occurs when no player gains by unilaterally changing strategy.", answer: "Nash equilibrium", acceptableAnswers: ["A Nash equilibrium", "John Nash"])
                ]
            ),
            TriviaCategory(
                id: "d2-medicine",
                title: "HUMAN BODY",
                clues: [
                    Clue(value: 400, prompt: "Measuring roughly 20 square feet in adults, this is the human body's largest organ.", answer: "The skin", acceptableAnswers: ["Skin"]),
                    Clue(value: 800, prompt: "Located in the upper leg, this is the longest and strongest bone in the human skeleton.", answer: "The femur", acceptableAnswers: ["Femur", "Thighbone"]),
                    Clue(value: 1200, prompt: "This butterfly-shaped gland at the base of the neck produces hormones that regulate metabolism.", answer: "The thyroid", acceptableAnswers: ["Thyroid", "Thyroid gland"]),
                    Clue(value: 1600, prompt: "The smallest bones in the human body—the malleus, incus, and stapes—are located inside this sensory organ.", answer: "The ear", acceptableAnswers: ["Middle ear", "Inner ear", "Ear"]),
                    Clue(value: 2000, prompt: "Named for a French physician, this region of the frontal lobe plays a critical role in speech production.", answer: "Broca's area", acceptableAnswers: ["Broca area"])
                ]
            ),
            TriviaCategory(
                id: "d2-math",
                title: "NUMBERS & LOGIC",
                clues: [
                    Clue(value: 400, prompt: "The only even prime number, it is also the base of the binary system.", answer: "2", acceptableAnswers: ["Two"]),
                    Clue(value: 800, prompt: "In this famous sequence starting 1, 1, 2, 3, 5, 8, 13, each number is the sum of the two preceding ones.", answer: "The Fibonacci sequence", acceptableAnswers: ["Fibonacci", "Fibonacci numbers"]),
                    Clue(value: 1200, prompt: "Approximately 1.618, this irrational proportion is designated by the Greek letter phi.", answer: "The golden ratio", acceptableAnswers: ["Golden ratio", "Golden mean"]),
                    Clue(value: 1600, prompt: "This famous probability puzzle named after a game-show host shows why switching doors doubles your chance of winning a car.", answer: "The Monty Hall problem", acceptableAnswers: ["Monty Hall"]),
                    Clue(value: 2000, prompt: "Proven by Andrew Wiles in 1994, this 17th-century conjecture states that a^n + b^n = c^n has no positive integer solutions for n greater than 2.", answer: "Fermat's Last Theorem", acceptableAnswers: ["Fermat's theorem"])
                ]
            ),
            TriviaCategory(
                id: "d2-oceans",
                title: "SEAS & EXPLORERS",
                clues: [
                    Clue(value: 400, prompt: "Covering more than 30 percent of Earth's surface, this is the largest and deepest of the world's oceans.", answer: "The Pacific Ocean", acceptableAnswers: ["Pacific"]),
                    Clue(value: 800, prompt: "Completed in 1914, this 51-mile artificial waterway connects the Atlantic and Pacific oceans across Central America.", answer: "The Panama Canal", acceptableAnswers: ["Panama Canal"]),
                    Clue(value: 1200, prompt: "Nearly 36,000 feet below sea level, Challenger Deep sits at the southern end of this western Pacific trench.", answer: "The Mariana Trench", acceptableAnswers: ["Marianas Trench"]),
                    Clue(value: 1600, prompt: "In 1911, this Norwegian explorer led the first expedition to reach the geographic South Pole.", answer: "Roald Amundsen", acceptableAnswers: ["Amundsen"], isDailyDouble: true),
                    Clue(value: 2000, prompt: "Bordered only by four ocean currents rather than coastlines, this North Atlantic sea is named for its floating mats of brown algae.", answer: "The Sargasso Sea", acceptableAnswers: ["Sargasso"])
                ]
            ),
            TriviaCategory(
                id: "d2-philosophy",
                title: "BIG THINKERS",
                clues: [
                    Clue(value: 400, prompt: "\"I think, therefore I am\"—or \"Cogito, ergo sum\"—was coined by this 17th-century French philosopher.", answer: "Rene Descartes", acceptableAnswers: ["Descartes", "René Descartes"]),
                    Clue(value: 800, prompt: "In \"The Republic\", this ancient Greek philosopher used the Allegory of the Cave to illustrate the nature of reality and knowledge.", answer: "Plato"),
                    Clue(value: 1200, prompt: "This 14th-century English friar's namesake \"razor\" favors the simplest explanation that fits the evidence.", answer: "William of Ockham", acceptableAnswers: ["Ockham", "Occam", "Occam's Razor"]),
                    Clue(value: 1600, prompt: "Roman Emperor Marcus Aurelius wrote his personal journal \"Meditations\" as a classic text of this ancient school of philosophy.", answer: "Stoicism", acceptableAnswers: ["Stoic philosophy"]),
                    Clue(value: 2000, prompt: "This 18th-century German philosopher from Konigsberg formulated the Categorical Imperative in his writings on ethics.", answer: "Immanuel Kant", acceptableAnswers: ["Kant"])
                ]
            )
        ]

        let finalClue = FinalClue(
            category: "WORLD GEOGRAPHY",
            prompt: "Counting its overseas regions, this European country shares its longest international land border not in Europe, but with Brazil.",
            answer: "France",
            acceptableAnswers: ["French Republic"]
        )

        return GameBoard(
            id: "bundled-showdown",
            title: "Living Room Showdown",
            description: "Nature, American landmarks, TV classics, everyday inventions, world wonders, and brainy double-round categories.",
            difficulty: "Tournament",
            isBundled: true,
            singleRound: fixedSingle,
            doubleRound: doubleRound,
            finalClue: finalClue
        )
    }
}
