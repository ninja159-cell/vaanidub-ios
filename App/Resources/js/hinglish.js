// Hinglish: turn YouTube's formal ("shuddh") Hindi into everyday Hindi the way people talk,
// with the English words people actually use kept in English (written in Devanagari so the
// Hindi voices pronounce them naturally).
//
// Three tiers, applied to one line at a time:
//  1. EVERYDAY  – formal Hindi -> everyday Hindi/English (always; e.g. कृपया -> प्लीज़)
//  2. ENGLISH   – a Hindi word goes back to English only when the English line really has that
//                 word (e.g. "system" + प्रणाली -> सिस्टम). This keeps it safe: no guessing.
//  3. TITLES    – Capitalised names made of ordinary words ("Silver Night", "Golden Crow") that
//                 YouTube translated word by word ("चांदी की रात") go back to English
//                 ("सिल्वर नाइट").
'use strict';

const D = '\\u0900-\\u0963\\u0966-\\u097F'; // Devanagari letters and signs, not the danda (।)
const NOT_DEV_BEFORE = `(?<![${D}])`;
const NOT_DEV_AFTER = `(?![${D}])`;

// formal -> everyday (no English needed in the source line). Only swaps that keep the grammar:
// same gender, same part of speech, or whole verb phrases. Longest phrases are tried first.
const EVERYDAY = [
  // politeness / fillers
  ['कृपया', 'प्लीज़'],
  ['धन्यवाद', 'थैंक यू'],
  ['बहुत-बहुत धन्यवाद', 'थैंक यू सो मच'],
  ['क्षमा करें', 'सॉरी'],
  ['क्षमा कीजिए', 'सॉरी'],
  ['मुझे क्षमा करें', 'मुझे माफ़ करो'],
  ['मुझे क्षमा करो', 'मुझे माफ़ करो'],
  ['क्षमा करना', 'माफ़ करना'],
  ['को क्षमा करें', 'को माफ़ करें'],
  ['को क्षमा कीजिए', 'को माफ़ कीजिए'],
  ['को क्षमा करो', 'को माफ़ करो'],
  ['को क्षमा कर दें', 'को माफ़ कर दें'],
  ['क्षमा कर दो', 'माफ़ कर दो'],
  ['क्षमा कर दें', 'माफ़ कर दें'],
  ['क्षमा कर', 'माफ़ कर'],
  ['क्षमा', 'माफ़ी'],
  ['हम्म,', ''],
  ['हम्म', ''],
  ['उम्म,', ''],
  ['उम्म', ''],
  // connectors and adverbs
  ['वास्तव में', 'सच में'],
  ['सचमुच का', 'सच का'],
  ['सचमुच की', 'सच की'],
  ['सचमुच के', 'सच के'],
  ['सचमुच', 'सच में'],
  ['वाकई में', 'सच में'],
  ['अत्यधिक', 'बहुत ज़्यादा'],
  ['अत्यंत', 'बहुत'],
  ['केवल', 'सिर्फ़'],
  ['परंतु', 'लेकिन'],
  ['परन्तु', 'लेकिन'],
  ['किंतु', 'लेकिन'],
  ['किन्तु', 'लेकिन'],
  ['यदि', 'अगर'],
  ['अतः', 'इसलिए'],
  ['चूंकि', 'क्योंकि'],
  ['चूँकि', 'क्योंकि'],
  ['तत्काल', 'तुरंत'],
  ['शीघ्र', 'जल्दी'],
  ['शीघ्रता से', 'जल्दी से'],
  ['अचानक से', 'अचानक'],
  ['पुनः', 'फिर से'],
  ['अधिक', 'ज़्यादा'],
  ['अधिकतर', 'ज़्यादातर'],
  ['प्रत्येक', 'हर'],
  ['कोई अन्य', 'कोई और'],
  ['किसी अन्य', 'किसी और'],
  ['अन्य', 'दूसरे'],
  ['के निकट', 'के पास'],
  ['निकट', 'पास'],
  ['के पश्चात', 'के बाद'],
  ['पश्चात', 'बाद में'],
  ['के द्वारा', 'से'],
  ['हेतु', 'के लिए'],
  ['प्रतीत होता है', 'लगता है'],
  ['प्रतीत होती है', 'लगती है'],
  ['प्रतीत हो रहा है', 'लग रहा है'],
  ['पर्याप्त', 'काफ़ी'],
  ['निश्चित रूप से', 'पक्का'],
  ['निःसंदेह', 'बेशक'],
  ['अवश्य', 'ज़रूर'],
  ['आवश्यकता', 'ज़रूरत'],
  ['आवश्यक', 'ज़रूरी'],
  ['उत्तम', 'बढ़िया'],
  ['सर्वश्रेष्ठ', 'बेस्ट'],
  ['आश्चर्यजनक', 'अमेज़िंग'],
  ['अविश्वसनीय', 'अनबिलीवेबल'],
  ['असंभव', 'इम्पॉसिबल'],
  ['प्रारंभ', 'शुरू'],
  ['आरंभ', 'शुरू'],
  ['समाप्त', 'ख़त्म'],
  ['सफलतापूर्वक', 'सक्सेसफ़ुली'],
  // verbs and verb phrases
  ['प्रतीक्षा करो', 'वेट करो'],
  ['प्रतीक्षा करें', 'वेट करो'],
  ['प्रतीक्षा कीजिए', 'वेट कीजिए'],
  ['प्रतीक्षा', 'इंतज़ार'],
  ['प्रयास करो', 'कोशिश करो'],
  ['प्रयास करें', 'कोशिश करो'],
  ['प्रयास कर', 'कोशिश कर'],
  ['प्रयास किया', 'कोशिश की'],
  ['सहायता करो', 'मदद करो'],
  ['सहायता करें', 'मदद करो'],
  ['सहायता कर', 'मदद कर'],
  ['सहायता', 'मदद'],
  ['स्मरण रखो', 'याद रखो'],
  ['स्मरण रखना', 'याद रखना'],
  ['स्मरण है', 'याद है'],
  ['उपयोग करो', 'यूज़ करो'],
  ['उपयोग करें', 'यूज़ करो'],
  ['उपयोग कर', 'यूज़ कर'],
  ['उपयोग', 'इस्तेमाल'],
  ['आत्मसमर्पण कर', 'सरेंडर कर'],
  ['आत्मसमर्पण', 'सरेंडर'],
  ['स्वीकार कर', 'एक्सेप्ट कर'],
  ['आमंत्रित कर', 'इनवाइट कर'],
  ['आमंत्रित', 'इनवाइट'],
  ['नष्ट कर', 'तबाह कर'],
  ['नष्ट हो', 'तबाह हो'],
  ['अध्ययन कर', 'पढ़ाई कर'],
  ['अध्ययन', 'पढ़ाई'],
  ['चिंतित', 'परेशान'],
  ['प्रसन्न', 'ख़ुश'],
  ['क्रोधित', 'गुस्से में'],
  ['भयभीत', 'डरा हुआ'],
  // nouns (same gender)
  ['प्रश्न', 'सवाल'],
  ['उत्तर दो', 'जवाब दो'],
  ['उत्तर दें', 'जवाब दो'],
  ['निर्णय', 'फ़ैसला'],
  ['मृत्यु', 'मौत'],
  ['शत्रु', 'दुश्मन'],
  ['शत्रुओं', 'दुश्मनों'],
  ['मित्र', 'दोस्त'],
  ['मित्रों', 'दोस्तों'],
  ['स्त्री', 'औरत'],
  ['बालक', 'लड़का'],
  ['बालिका', 'लड़की'],
  ['व्यक्ति', 'इंसान'],
  ['भोजन', 'खाना'],
  ['वर्ष', 'साल'],
  ['वर्षों', 'सालों'],
  ['प्रतिदिन', 'रोज़'],
  ['कठिन', 'मुश्किल'],
  ['तीव्र', 'तेज़'],
  ['क्रोध', 'गुस्सा'],
  ['भय', 'डर'],
  ['मूर्ख', 'बेवकूफ़'],
  ['मूर्खों', 'बेवकूफ़ों'],
  ['मार्ग', 'रास्ता'],
  ['कक्ष', 'कमरा'],
  ['उपस्थित', 'मौजूद'],
  ['आनंद', 'मज़ा'],
  ['उपहार', 'गिफ़्ट'],
  ['अनुमति', 'परमिशन'],
  ['आदेश', 'ऑर्डर'],
  ['नियम', 'रूल'],
  ['नियमों', 'रूल्स'],
  ['के विवाह', 'की शादी'],
  ['का विवाह', 'की शादी'],
  ['विवाह', 'शादी'],
  ['रोगी', 'मरीज़'],
  ['औषधि', 'दवा'],
  ['गीत', 'गाना'],
  ['सगाई', 'एंगेजमेंट'],
  ['अपमान', 'इंसल्ट'],
  ['व्यक्तिगत रूप से', 'पर्सनली'],
  ['व्यक्तिगत', 'पर्सनल'],
  ['श्वेत', 'सफ़ेद'],
  ['अज्ञात', 'अनजान'],
  ['विद्यालय', 'स्कूल'],
  ['महाविद्यालय', 'कॉलेज'],
  ['विश्वविद्यालय', 'यूनिवर्सिटी'],
  ['रेलगाड़ी', 'ट्रेन'],
  ['चलचित्र', 'फ़िल्म'],
  ['दूरदर्शन', 'टीवी'],
  ['दूरभाष', 'फ़ोन'],
  ['संगणक', 'कंप्यूटर'],
  ['अंतर्जाल', 'इंटरनेट'],
  ['विद्युत', 'बिजली'],
];

// Hindi words -> English (Devanagari spelling), only if the English line has one of `en`
// (also its -s/-es/-ed/-ing forms). Plural/oblique Hindi forms are added automatically and
// get the English plural ("समस्याएँ" -> "प्रॉब्लम्स").
const ENGLISH = [
  { en: ['system'], hi: ['प्रणाली'], to: 'सिस्टम' },
  { en: ['host'], hi: ['मेजबान', 'मेज़बान'], to: 'होस्ट' },
  { en: ['reward'], hi: ['पुरस्कार', 'इनाम'], to: 'रिवॉर्ड' },
  { en: ['level'], hi: ['स्तर'], to: 'लेवल' },
  { en: ['realm'], hi: ['क्षेत्र', 'लोक'], to: 'रेल्म' },
  { en: ['power'], hi: ['शक्ति', 'ताकत', 'ताक़त'], to: 'पावर' },
  { en: ['powerful'], hi: ['शक्तिशाली', 'ताकतवर', 'ताक़तवर'], to: 'पावरफ़ुल' },
  { en: ['strong', 'strongest'], hi: ['मजबूत', 'मज़बूत'], to: 'स्ट्रॉन्ग' },
  { en: ['energy'], hi: ['ऊर्जा'], to: 'एनर्जी' },
  { en: ['talent'], hi: ['प्रतिभा'], to: 'टैलेंट' },
  { en: ['genius'], hi: ['प्रतिभाशाली'], to: 'जीनियस' },
  { en: ['skill'], hi: ['कौशल'], to: 'स्किल' },
  { en: ['technique'], hi: ['तकनीक'], to: 'टेक्नीक' },
  { en: ['ability', 'abilities'], hi: ['क्षमता'], to: 'एबिलिटी' },
  { en: ['capable', 'able'], hi: ['सक्षम'], to: 'काबिल' },
  { en: ['aura'], hi: ['आभा'], to: 'ऑरा' },
  { en: ['body'], hi: ['शरीर'], to: 'बॉडी' },
  { en: ['problem'], hi: ['समस्या'], to: 'प्रॉब्लम' },
  { en: ['important'], hi: ['महत्वपूर्ण', 'महत्त्वपूर्ण'], to: 'इम्पॉर्टेंट' },
  { en: ['activate'], hi: ['सक्रिय'], to: 'एक्टिवेट' },
  { en: ['integrate'], hi: ['एकीकृत'], to: 'इंटीग्रेट' },
  { en: ['awaken'], hi: ['जागृत'], to: 'अवेकन' },
  { en: ['bind', 'bound'], hi: ['बांधना', 'बाँधना'], to: 'बाइंड करना' },
  { en: ['master'], hi: ['स्वामी', 'गुरुजी', 'गुरु'], to: 'मास्टर' },
  { en: ['lord'], hi: ['स्वामी', 'प्रभु'], to: 'लॉर्ड' },
  { en: ['sir'], hi: ['श्रीमान', 'महोदय'], to: 'सर' },
  { en: ['madam', "ma'am"], hi: ['महोदया'], to: 'मैडम' },
  { en: ['lady'], hi: ['महिला'], to: 'लेडी' },
  { en: ['boss'], hi: ['मालिक'], to: 'बॉस' },
  { en: ['chief', 'head', 'patriarch'], hi: ['मुखिया'], to: 'हेड' },
  { en: ['member'], hi: ['सदस्य'], to: 'मेंबर' },
  { en: ['team'], hi: ['दल', 'टोली'], to: 'टीम' },
  { en: ['plan'], hi: ['योजना'], to: 'प्लान' },
  { en: ['mission'], hi: ['अभियान'], to: 'मिशन' },
  { en: ['task'], hi: ['कार्य'], to: 'टास्क' },
  { en: ['quest'], hi: ['खोज'], to: 'क्वेस्ट' },
  { en: ['item'], hi: ['वस्तु'], to: 'आइटम' },
  { en: ['treasure'], hi: ['खजाना', 'खज़ाना'], to: 'ट्रेज़र' },
  { en: ['artifact', 'artefact'], hi: ['कलाकृति'], to: 'आर्टिफ़ैक्ट' },
  { en: ['formation'], hi: ['गठन', 'संरचना'], to: 'फ़ॉर्मेशन' },
  { en: ['cultivation'], hi: ['साधना', 'खेती'], to: 'कल्टिवेशन' },
  { en: ['sect'], hi: ['संप्रदाय', 'पंथ'], to: 'सेक्ट' },
  { en: ['elder'], hi: ['वरिष्ठ', 'बुजुर्ग', 'बुज़ुर्ग'], to: 'एल्डर' },
  { en: ['immortal'], hi: ['अमर'], to: 'इमॉर्टल' },
  { en: ['monster'], hi: ['राक्षस'], to: 'मॉन्स्टर' },
  { en: ['demon'], hi: ['राक्षस', 'दानव'], to: 'डीमन' },
  { en: ['dragon'], hi: ['अजगर'], to: 'ड्रैगन' },
  { en: ['legend', 'legendary'], hi: ['पौराणिक', 'किंवदंती'], to: 'लेजेंडरी' },
  { en: ['secret'], hi: ['रहस्य', 'गुप्त'], to: 'सीक्रेट' },
  { en: ['forbidden'], hi: ['निषिद्ध', 'वर्जित'], to: 'फ़ॉरबिडन' },
  { en: ['curse'], hi: ['श्राप', 'शाप'], to: 'कर्स' },
  { en: ['seal'], hi: ['मुहर'], to: 'सील' },
  { en: ['continent'], hi: ['महाद्वीप'], to: 'कॉन्टिनेंट' },
  { en: ['magic'], hi: ['जादू'], to: 'मैजिक' },
  { en: ['magical'], hi: ['जादुई'], to: 'मैजिकल' },
  { en: ['mage', 'magician', 'wizard'], hi: ['जादूगर'], to: 'मेज' },
  { en: ['spell'], hi: ['मंत्र'], to: 'स्पेल' },
  { en: ['potion'], hi: ['औषधि'], to: 'पोशन' },
  { en: ['armor', 'armour'], hi: ['कवच'], to: 'आर्मर' },
  { en: ['beast'], hi: ['पशु', 'जानवर'], to: 'बीस्ट' },
  { en: ['giant'], hi: ['विशालकाय'], to: 'जायंट' },
  { en: ['guild'], hi: ['संघ'], to: 'गिल्ड' },
  { en: ['dungeon'], hi: ['कालकोठरी'], to: 'डंजन' },
  { en: ['hunter'], hi: ['शिकारी'], to: 'हंटर' },
  { en: ['rank'], hi: ['पद', 'श्रेणी'], to: 'रैंक' },
  { en: ['class'], hi: ['वर्ग', 'कक्षा'], to: 'क्लास' },
  { en: ['grade'], hi: ['श्रेणी'], to: 'ग्रेड' },
  { en: ['damage'], hi: ['नुकसान', 'क्षति'], to: 'डैमेज' },
  { en: ['speed'], hi: ['गति'], to: 'स्पीड' },
  { en: ['limit'], hi: ['सीमा'], to: 'लिमिट' },
  { en: ['champion'], hi: ['विजेता'], to: 'चैंपियन' },
  { en: ['winner'], hi: ['विजेता'], to: 'विनर' },
  { en: ['prince'], hi: ['राजकुमार'], to: 'प्रिंस' },
  { en: ['princess'], hi: ['राजकुमारी'], to: 'प्रिंसेस' },
  { en: ['knight'], hi: ['शूरवीर', 'योद्धा'], to: 'नाइट' },
  { en: ['captain'], hi: ['कप्तान'], to: 'कैप्टन' },
  { en: ['general'], hi: ['सेनापति'], to: 'जनरल' },
  { en: ['army'], hi: ['सेना'], to: 'आर्मी' },
  { en: ['soldier'], hi: ['सैनिक'], to: 'सोल्जर' },
  { en: ['guard'], hi: ['रक्षक', 'पहरेदार'], to: 'गार्ड' },
  { en: ['defense', 'defence', 'defend'], hi: ['रक्षा'], to: 'डिफ़ेंस' },
  { en: ['protect'], hi: ['रक्षा'], to: 'प्रोटेक्ट' },
  { en: ['contract'], hi: ['अनुबंध'], to: 'कॉन्ट्रैक्ट' },
  { en: ['deal'], hi: ['सौदा'], to: 'डील' },
  { en: ['offer'], hi: ['प्रस्ताव'], to: 'ऑफ़र' },
  { en: ['condition'], hi: ['शर्त'], to: 'कंडीशन' },
  { en: ['situation'], hi: ['स्थिति', 'हालात'], to: 'सिचुएशन' },
  { en: ['special'], hi: ['विशेष'], to: 'स्पेशल' },
  { en: ['normal'], hi: ['सामान्य'], to: 'नॉर्मल' },
  { en: ['simple'], hi: ['सरल'], to: 'सिंपल' },
  { en: ['perfect'], hi: ['परिपूर्ण', 'उत्तम'], to: 'परफ़ेक्ट' },
  { en: ['original'], hi: ['मूल'], to: 'ओरिजिनल' },
  { en: ['property', 'properties'], hi: ['संपत्ति'], to: 'प्रॉपर्टी' },
  { en: ['respect', 'respected'], hi: ['सम्मान'], to: 'रिस्पेक्ट' },
  { en: ['letter'], hi: ['पत्र'], to: 'लेटर' },
  { en: ['conference', 'meeting'], hi: ['सम्मेलन', 'बैठक'], to: 'मीटिंग' },
  { en: ['entry', 'enter'], hi: ['प्रवेश'], to: 'एंट्री' },
  { en: ['art'], hi: ['कला'], to: 'आर्ट' },
  { en: ['chance'], hi: ['मौका', 'मौक़ा', 'अवसर'], to: 'चांस' },
  { en: ['idea'], hi: ['विचार'], to: 'आइडिया' },
  { en: ['time'], hi: ['समय'], to: 'टाइम' },
  { en: ['status'], hi: ['स्थिति'], to: 'स्टेटस' },
  { en: ['control'], hi: ['नियंत्रण'], to: 'कंट्रोल' },
  { en: ['attack'], hi: ['हमला', 'आक्रमण'], to: 'अटैक' },
  { en: ['fight'], hi: ['लड़ाई'], to: 'फ़ाइट' },
  { en: ['battle'], hi: ['लड़ाई', 'युद्ध'], to: 'बैटल' },
  { en: ['match'], hi: ['मुकाबला', 'मुक़ाबला'], to: 'मैच' },
  { en: ['test'], hi: ['परीक्षण', 'परीक्षा'], to: 'टेस्ट' },
  { en: ['exam'], hi: ['परीक्षा'], to: 'एग्ज़ाम' },
  { en: ['result'], hi: ['परिणाम'], to: 'रिज़ल्ट' },
  { en: ['success'], hi: ['सफलता'], to: 'सक्सेस' },
  { en: ['upgrade'], hi: ['उन्नत', 'उन्नयन'], to: 'अपग्रेड' },
  { en: ['training', 'train'], hi: ['प्रशिक्षण'], to: 'ट्रेनिंग' },
  { en: ['practice'], hi: ['अभ्यास'], to: 'प्रैक्टिस' },
  { en: ['experience'], hi: ['अनुभव'], to: 'एक्सपीरियंस' },
  { en: ['feeling'], hi: ['भावना'], to: 'फ़ीलिंग' },
  { en: ['emotion'], hi: ['भावना'], to: 'इमोशन' },
  { en: ['confidence'], hi: ['आत्मविश्वास'], to: 'कॉन्फ़िडेंस' },
  { en: ['focus'], hi: ['ध्यान'], to: 'फ़ोकस' },
  { en: ['goal'], hi: ['लक्ष्य'], to: 'गोल' },
  { en: ['target'], hi: ['लक्ष्य', 'निशाना'], to: 'टारगेट' },
  { en: ['mindset'], hi: ['मानसिकता'], to: 'माइंडसेट' },
  { en: ['motivation', 'motivated'], hi: ['प्रेरणा'], to: 'मोटिवेशन' },
  { en: ['career'], hi: ['कैरियर', 'करियर'], to: 'करियर' },
  { en: ['business'], hi: ['व्यवसाय', 'व्यापार'], to: 'बिज़नेस' },
  { en: ['market'], hi: ['बाज़ार', 'बाजार'], to: 'मार्केट' },
  { en: ['investment', 'invest'], hi: ['निवेश'], to: 'इन्वेस्टमेंट' },
  { en: ['growth', 'grow'], hi: ['विकास'], to: 'ग्रोथ' },
  { en: ['process'], hi: ['प्रक्रिया'], to: 'प्रोसेस' },
  { en: ['research'], hi: ['शोध', 'अनुसंधान'], to: 'रिसर्च' },
  { en: ['science'], hi: ['विज्ञान'], to: 'साइंस' },
  { en: ['technology'], hi: ['प्रौद्योगिकी', 'तकनीक'], to: 'टेक्नोलॉजी' },
  { en: ['data'], hi: ['आंकड़े', 'आँकड़े', 'डेटा'], to: 'डेटा' },
  { en: ['information', 'info'], hi: ['सूचना', 'जानकारी'], to: 'इन्फ़ॉर्मेशन' },
  { en: ['message'], hi: ['संदेश'], to: 'मैसेज' },
  { en: ['account'], hi: ['खाता'], to: 'अकाउंट' },
  { en: ['project'], hi: ['परियोजना'], to: 'प्रोजेक्ट' },
  { en: ['character'], hi: ['चरित्र', 'पात्र'], to: 'कैरेक्टर' },
  { en: ['hero'], hi: ['नायक'], to: 'हीरो' },
  { en: ['villain'], hi: ['खलनायक'], to: 'विलेन' },
  { en: ['scene'], hi: ['दृश्य'], to: 'सीन' },
  { en: ['episode'], hi: ['प्रकरण', 'कड़ी'], to: 'एपिसोड' },
  { en: ['chapter'], hi: ['अध्याय'], to: 'चैप्टर' },
  { en: ['series'], hi: ['श्रृंखला', 'शृंखला'], to: 'सीरीज़' },
  { en: ['comment'], hi: ['टिप्पणी'], to: 'कमेंट' },
  { en: ['share'], hi: ['साझा'], to: 'शेयर' },
  { en: ['support'], hi: ['समर्थन'], to: 'सपोर्ट' },
  { en: ['officer'], hi: ['अधिकारी'], to: 'ऑफ़िसर' },
  { en: ['manager'], hi: ['प्रबंधक'], to: 'मैनेजर' },
  { en: ['president'], hi: ['अध्यक्ष', 'राष्ट्रपति'], to: 'प्रेसिडेंट' },
  { en: ['secretary'], hi: ['सचिव'], to: 'सेक्रेटरी' },
  { en: ['safe'], hi: ['सुरक्षित'], to: 'सेफ़' },
  { en: ['security'], hi: ['सुरक्षा'], to: 'सिक्योरिटी' },
  { en: ['emergency'], hi: ['आपातकाल', 'आपात स्थिति'], to: 'इमरजेंसी' },
  { en: ['accident'], hi: ['दुर्घटना'], to: 'एक्सीडेंट' },
  { en: ['operation'], hi: ['शल्यचिकित्सा', 'अभियान'], to: 'ऑपरेशन' },
  { en: ['list'], hi: ['सूची'], to: 'लिस्ट' },
  { en: ['number'], hi: ['संख्या'], to: 'नंबर' },
  { en: ['percent'], hi: ['प्रतिशत'], to: 'परसेंट' },
  { en: ['birthday'], hi: ['जन्मदिन'], to: 'बर्थडे' },
  { en: ['party'], hi: ['दावत'], to: 'पार्टी' },
  { en: ['gift'], hi: ['उपहार', 'तोहफ़ा', 'तोहफा'], to: 'गिफ़्ट' },
  { en: ['dress'], hi: ['पोशाक'], to: 'ड्रेस' },
  { en: ['style'], hi: ['शैली'], to: 'स्टाइल' },
  { en: ['photo', 'picture'], hi: ['चित्र', 'तस्वीर'], to: 'फ़ोटो' },
  { en: ['music'], hi: ['संगीत'], to: 'म्यूज़िक' },
  { en: ['dance'], hi: ['नृत्य'], to: 'डांस' },
  { en: ['movie'], hi: ['फ़िल्म', 'फिल्म'], to: 'मूवी' },
  { en: ['actor'], hi: ['अभिनेता'], to: 'एक्टर' },
  { en: ['actress'], hi: ['अभिनेत्री'], to: 'एक्ट्रेस' },
  { en: ['director'], hi: ['निर्देशक'], to: 'डायरेक्टर' },
  { en: ['audience'], hi: ['दर्शक'], to: 'ऑडियंस' },
  { en: ['fan'], hi: ['प्रशंसक'], to: 'फ़ैन' },
  { en: ['girlfriend'], hi: ['प्रेमिका'], to: 'गर्लफ़्रेंड' },
  { en: ['boyfriend'], hi: ['प्रेमी'], to: 'बॉयफ़्रेंड' },
  { en: ['seriously'], hi: ['गंभीरता से'], to: 'सीरियसली' },
  { en: ['actually'], hi: ['असल में'], to: 'एक्चुअली' },
  { en: ['finally'], hi: ['अंततः', 'आख़िरकार', 'आखिरकार'], to: 'फ़ाइनली' },
  { en: ['exactly'], hi: ['बिल्कुल', 'ठीक-ठीक'], to: 'एग्ज़ैक्टली' },
  { en: ['amazing'], hi: ['अद्भुत'], to: 'अमेज़िंग' },
  { en: ['okay', 'ok'], hi: ['ठीक है'], to: 'ओके' },
  { en: ['welcome'], hi: ['स्वागत है'], to: 'वेलकम' },
  { en: ['family'], hi: ['परिवार'], to: 'फ़ैमिली' },
  { en: ['school'], hi: ['विद्यालय'], to: 'स्कूल' },
  { en: ['teacher'], hi: ['शिक्षक', 'अध्यापक'], to: 'टीचर' },
  { en: ['student'], hi: ['छात्र', 'विद्यार्थी'], to: 'स्टूडेंट' },
  { en: ['doctor'], hi: ['चिकित्सक'], to: 'डॉक्टर' },
  { en: ['hospital'], hi: ['अस्पताल'], to: 'हॉस्पिटल' },
  { en: ['office'], hi: ['कार्यालय', 'दफ़्तर', 'दफ्तर'], to: 'ऑफ़िस' },
  { en: ['company'], hi: ['संस्था'], to: 'कंपनी' },
  { en: ['phone', 'mobile'], hi: ['दूरभाष'], to: 'फ़ोन' },
  { en: ['computer'], hi: ['संगणक'], to: 'कंप्यूटर' },
  { en: ['news'], hi: ['समाचार', 'ख़बर', 'खबर'], to: 'न्यूज़' },
  { en: ['free'], hi: ['मुफ़्त', 'मुफ्त', 'निःशुल्क'], to: 'फ़्री' },
  { en: ['subscribe'], hi: ['सदस्यता लें', 'सदस्यता'], to: 'सब्सक्राइब' },
];

// Plural/oblique Hindi forms of a noun, mapped to [form, plural?]
const CONS = /[क-हक़-य़]$/;
function hiForms(w) {
  if (/\s/.test(w)) return [[w, false]];
  const out = [[w, false]];
  const stem = w.slice(0, -1);
  if (w.endsWith('ा')) out.push([stem + 'े', false], [stem + 'ों', true], [w + 'एँ', true], [w + 'एं', true], [w + 'ओं', true]);
  else if (w.endsWith('ी') || w.endsWith('ि')) out.push([stem + 'ियाँ', true], [stem + 'ियां', true], [stem + 'ियों', true]);
  else if (w.endsWith('ु') || w.endsWith('ू')) out.push([stem + 'ुएँ', true], [stem + 'ुएं', true], [stem + 'ुओं', true]);
  else if (CONS.test(w) || w.endsWith('़')) out.push([w + 'ों', true], [w + 'ें', true]);
  return out;
}
// English plural in Devanagari: प्रॉब्लम -> प्रॉब्लम्स, एनर्जी -> एनर्जीज़
function enPlural(to) {
  if (/\s/.test(to)) return to;
  return CONS.test(to) || to.endsWith('़') ? to + '्स' : to + 'ज़';
}

// words used in names/titles: Hindi forms and the English word in Devanagari
const TITLE = {
  silver: [['चांदी', 'चाँदी', 'रजत'], 'सिल्वर'],
  golden: [['सुनहरा', 'सुनहरी', 'सुनहरे', 'स्वर्ण', 'स्वर्णिम'], 'गोल्डन'],
  gold: [['सोना', 'स्वर्ण'], 'गोल्ड'],
  night: [['रात', 'रात्रि'], 'नाइट'],
  moon: [['चाँद', 'चांद', 'चंद्रमा', 'चंद्र'], 'मून'],
  sun: [['सूरज', 'सूर्य'], 'सन'],
  star: [['तारा', 'सितारा'], 'स्टार'],
  sky: [['आकाश', 'आसमान'], 'स्काई'],
  heaven: [['स्वर्ग'], 'हेवन'],
  heavenly: [['स्वर्गीय', 'दिव्य'], 'हेवनली'],
  divine: [['दिव्य'], 'डिवाइन'],
  hell: [['नरक'], 'हेल'],
  shadow: [['छाया', 'परछाई'], 'शैडो'],
  dark: [['अंधेरा', 'अंधेरी', 'अंधकार', 'काला', 'काली'], 'डार्क'],
  black: [['काला', 'काली', 'काले'], 'ब्लैक'],
  white: [['सफ़ेद', 'सफेद', 'श्वेत'], 'व्हाइट'],
  red: [['लाल'], 'रेड'],
  blue: [['नीला', 'नीली', 'नीले'], 'ब्लू'],
  green: [['हरा', 'हरी', 'हरे'], 'ग्रीन'],
  fire: [['आग', 'अग्नि'], 'फ़ायर'],
  flame: [['ज्वाला', 'लौ'], 'फ़्लेम'],
  ice: [['बर्फ़', 'बर्फ', 'हिम'], 'आइस'],
  thunder: [['गड़गड़ाहट', 'वज्र'], 'थंडर'],
  lightning: [['बिजली', 'तड़ित'], 'लाइटनिंग'],
  blood: [['खून', 'ख़ून', 'रक्त'], 'ब्लड'],
  iron: [['लोहा', 'लौह'], 'आयरन'],
  steel: [['इस्पात', 'फ़ौलाद'], 'स्टील'],
  crystal: [['स्फटिक', 'क्रिस्टल'], 'क्रिस्टल'],
  dragon: [['अजगर', 'ड्रैगन'], 'ड्रैगन'],
  phoenix: [['फ़ीनिक्स', 'फीनिक्स', 'अमरपक्षी'], 'फ़ीनिक्स'],
  tiger: [['बाघ', 'शेर'], 'टाइगर'],
  wolf: [['भेड़िया', 'भेड़िये'], 'वुल्फ़'],
  crow: [['कौआ', 'कौवा'], 'क्रो'],
  lotus: [['कमल'], 'लोटस'],
  sword: [['तलवार'], 'सोर्ड'],
  king: [['राजा'], 'किंग'],
  queen: [['रानी'], 'क्वीन'],
  emperor: [['सम्राट'], 'एम्परर'],
  lord: [['स्वामी', 'प्रभु'], 'लॉर्ड'],
  god: [['भगवान', 'देवता', 'ईश्वर'], 'गॉड'],
  saint: [['संत'], 'सेंट'],
  sage: [['ऋषि', 'मुनि'], 'सेज'],
  demon: [['राक्षस', 'दानव'], 'डीमन'],
  devil: [['शैतान'], 'डेविल'],
  ghost: [['भूत'], 'घोस्ट'],
  spirit: [['आत्मा'], 'स्पिरिट'],
  soul: [['आत्मा'], 'सोल'],
  palace: [['महल'], 'पैलेस'],
  tower: [['मीनार', 'टॉवर'], 'टावर'],
  gate: [['द्वार', 'दरवाज़ा', 'फाटक'], 'गेट'],
  sea: [['समुद्र', 'सागर'], 'सी'],
  mountain: [['पहाड़', 'पर्वत'], 'माउंटेन'],
  valley: [['घाटी'], 'वैली'],
  island: [['द्वीप', 'टापू'], 'आइलैंड'],
  forest: [['जंगल', 'वन'], 'फ़ॉरेस्ट'],
  city: [['शहर', 'नगर'], 'सिटी'],
  academy: [['अकादमी'], 'एकेडमी'],
  sect: [['संप्रदाय', 'पंथ'], 'सेक्ट'],
  supreme: [['सर्वोच्च'], 'सुप्रीम'],
  eternal: [['शाश्वत', 'अनंत'], 'इटरनल'],
  immortal: [['अमर'], 'इमॉर्टल'],
  great: [['महान'], 'ग्रेट'],
  holy: [['पवित्र'], 'होली'],
  sacred: [['पवित्र'], 'सेक्रेड'],
  void: [['शून्य'], 'वॉयड'],
  chaos: [['अराजकता'], 'केओस'],
  world: [['दुनिया', 'संसार', 'विश्व'], 'वर्ल्ड'],
  war: [['युद्ध'], 'वॉर'],
};
// oblique/feminine forms: कौआ -> कौए, कौवा -> कौवे, सुनहरा -> सुनहरे/सुनहरी
for (const k of Object.keys(TITLE)) {
  const f = TITLE[k][0];
  for (const w of f.slice()) {
    if (w.endsWith('ा')) f.push(w.slice(0, -1) + 'े', w.slice(0, -1) + 'ी');
    if (w.endsWith('आ')) f.push(w.slice(0, -1) + 'ए');
  }
  TITLE[k][0] = [...new Set(f)];
}
const CONNECT = '(?:\\s+(?:की|का|के|में|से|ऑफ़|ऑफ)\\s+|\\s+)';

const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const wordRe = (forms) => new RegExp(NOT_DEV_BEFORE + '(?:' + forms.map(esc).sort((a, b) => b.length - a.length).join('|') + ')' + NOT_DEV_AFTER, 'g');

const EVERYDAY_RE = EVERYDAY.slice().sort((a, b) => b[0].length - a[0].length).map(([from, to]) => [wordRe([from]), to]);
const ENGLISH_RE = ENGLISH.map((e) => {
  const map = new Map();
  for (const h of e.hi) for (const [f, pl] of hiForms(h)) if (!map.has(f)) map.set(f, pl ? enPlural(e.to) : e.to);
  return {
    ...e,
    map,
    re: wordRe([...map.keys()]),
    enRe: new RegExp('\\b(?:' + e.en.map(esc).join('|') + ")(?:s|es|ed|d|ing|'s)?\\b", 'i'),
  };
});

function permutations(a) {
  if (a.length <= 1) return [a];
  const out = [];
  a.forEach((x, i) => permutations([...a.slice(0, i), ...a.slice(i + 1)]).forEach((p) => out.push([x, ...p])));
  return out;
}

// "Silver Night", "the Golden Crow Sect": runs of 2–3 capitalised words we know
function titles(en) {
  const out = [];
  const words = (en || '').match(/[A-Za-z']+/g) || [];
  let run = [];
  const flush = () => {
    if (run.length >= 2) out.push(run.slice(0, 3));
    run = [];
  };
  for (const w of words) {
    const k = w.toLowerCase();
    if (/^[A-Z]/.test(w) && TITLE[k]) run.push(k);
    else flush();
  }
  flush();
  return out;
}

function toHinglish(hi, en) {
  if (!hi) return hi;
  let s = hi;
  // 3. titles first, while the words are still in YouTube's Hindi
  const tryTitle = (t) => {
    const to = t.map((k) => TITLE[k][1]).join(' ');
    for (const p of permutations(t)) {
      const re = new RegExp(NOT_DEV_BEFORE + p.map((k) => '(?:' + TITLE[k][0].map(esc).sort((a, b) => b.length - a.length).join('|') + ')').join(CONNECT) + NOT_DEV_AFTER, 'g');
      if (re.test(s)) {
        s = s.replace(re, to);
        return true;
      }
    }
    return false;
  };
  for (const t of titles(en)) {
    // whole name first, then its two-word parts ("Golden Crow" of "Golden Crow Sect")
    if (!tryTitle(t) && t.length === 3) tryTitle(t.slice(0, 2)) || tryTitle(t.slice(1));
  }
  // 2. English words that are really in the English line
  if (en) for (const e of ENGLISH_RE) if (e.enRe.test(en)) s = s.replace(e.re, (m) => e.map.get(m) || e.to);
  // 1. everyday words
  for (const [re, to] of EVERYDAY_RE) s = s.replace(re, to);
  // tidy what removed fillers leave behind
  return s.replace(/\s+([,।!?])/g, '$1').replace(/([।!?])[।.]+/g, '$1').replace(/^[\s,।]+/, '').replace(/,\s*,/g, ',').replace(/\s{2,}/g, ' ').trim();
}

module.exports = { toHinglish, titles };
