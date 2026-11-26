import 'dart:isolate';
import 'dart:math' as math;

// Local stations: pick cities, see the broadcast stations (and regional news
// and sports channels like News 12 New Jersey) within a radius of them that
// are in the playlist. Everything here is offline data plus matching on
// channel names, groups and tvg-ids: nothing is fetched.

class LocalCity {
  const LocalCity(this.id, this.name, this.lat, this.lon, this.aliases);
  final String id;
  final String name; // "New York, NY"
  final double lat, lon;

  /// How channel names and groups write the city, lowercase words. Short
  /// ones ("ny", "dc") are only used together with a network name.
  final List<String> aliases;

  String get shortName => name.split(',').first;
}

enum StationKind { broadcast, news, sports }

class LocalStation {
  const LocalStation(
    this.market,
    this.call,
    this.network,
    this.dial,
    this.name, {
    this.at,
    this.aliases = const [],
    this.kind = StationKind.broadcast,
    this.weakCall = false,
    this.not = const [],
  });

  /// The [LocalCity.id] whose market it belongs to (and where it is, unless
  /// [at] says otherwise).
  final String market;

  /// Call sign ('' for cable channels).
  final String call;

  /// ABC, NBC… ('' for independents and cable).
  final String network;

  /// Over-the-air channel number (0 for cable).
  final int dial;
  final String name; // "PIX11", "News 12 New Jersey"

  /// Where it is, if not the market's city.
  final (double, double)? at;

  /// Other names, lowercase words ("pix 11"). Prefixed with '=' when the
  /// channel's name must be exactly that (for short ones like "yes"), with
  /// '~' when the words may come in any order ("New Jersey 12 News").
  final List<String> aliases;
  final StationKind kind;

  /// The call sign is also a word ("KING"): only trusted next to the
  /// station's number, network or city.
  final bool weakCall;

  /// Words that rule a name out ("WGN America" isn't WGN Chicago).
  final List<String> not;

  String get id => call.isNotEmpty ? call : '$market:$name';

  /// "CBS 2", "PIX11", "News 12 New Jersey".
  String get label => network.isNotEmpty && dial > 0 ? '$network $dial' : name;
}

const _trenton = (40.2206, -74.7597);

const kLocalCities = <LocalCity>[
  LocalCity('nyc', 'New York, NY', 40.7128, -74.0060, ['new york', 'nyc', 'ny', 'new york city', 'manhattan']),
  LocalCity('newark', 'Newark, NJ', 40.7357, -74.1724, ['newark', 'north jersey']),
  LocalCity('trenton', 'Trenton, NJ', 40.2206, -74.7597, ['trenton', 'central jersey']),
  LocalCity('phl', 'Philadelphia, PA', 39.9526, -75.1652, ['philadelphia', 'philly']),
  LocalCity('bos', 'Boston, MA', 42.3601, -71.0589, ['boston']),
  LocalCity('pvd', 'Providence, RI', 41.8240, -71.4128, ['providence', 'rhode island']),
  LocalCity('hfd', 'Hartford, CT', 41.7658, -72.6734, ['hartford', 'new haven', 'connecticut']),
  LocalCity('dc', 'Washington, DC', 38.9072, -77.0369, ['washington', 'washington dc', 'dc']),
  LocalCity('bal', 'Baltimore, MD', 39.2904, -76.6122, ['baltimore']),
  LocalCity('pit', 'Pittsburgh, PA', 40.4406, -79.9959, ['pittsburgh']),
  LocalCity('cle', 'Cleveland, OH', 41.4993, -81.6944, ['cleveland']),
  LocalCity('det', 'Detroit, MI', 42.3314, -83.0458, ['detroit']),
  LocalCity('chi', 'Chicago, IL', 41.8781, -87.6298, ['chicago']),
  LocalCity('min', 'Minneapolis, MN', 44.9778, -93.2650, ['minneapolis', 'twin cities', 'st paul', 'saint paul']),
  LocalCity('stl', 'St. Louis, MO', 38.6270, -90.1994, ['st louis', 'saint louis']),
  LocalCity('atl', 'Atlanta, GA', 33.7490, -84.3880, ['atlanta']),
  LocalCity('clt', 'Charlotte, NC', 35.2271, -80.8431, ['charlotte']),
  LocalCity('bna', 'Nashville, TN', 36.1627, -86.7816, ['nashville']),
  LocalCity('mia', 'Miami, FL', 25.7617, -80.1918, ['miami', 'south florida', 'fort lauderdale']),
  LocalCity('tpa', 'Tampa, FL', 27.9506, -82.4572, ['tampa', 'tampa bay', 'st petersburg']),
  LocalCity('orl', 'Orlando, FL', 28.5383, -81.3792, ['orlando']),
  LocalCity('hou', 'Houston, TX', 29.7604, -95.3698, ['houston']),
  LocalCity('dfw', 'Dallas–Fort Worth, TX', 32.7767, -96.7970, ['dallas', 'fort worth', 'dfw', 'dallas fort worth']),
  LocalCity('phx', 'Phoenix, AZ', 33.4484, -112.0740, ['phoenix', 'arizona']),
  LocalCity('den', 'Denver, CO', 39.7392, -104.9903, ['denver']),
  LocalCity('las', 'Las Vegas, NV', 36.1699, -115.1398, ['las vegas', 'vegas']),
  LocalCity('la', 'Los Angeles, CA', 34.0522, -118.2437, ['los angeles', 'socal', 'southern california']),
  LocalCity('sd', 'San Diego, CA', 32.7157, -117.1611, ['san diego']),
  LocalCity('sf', 'San Francisco, CA', 37.7749, -122.4194, ['san francisco', 'bay area', 'sf', 'oakland', 'san jose']),
  LocalCity('sac', 'Sacramento, CA', 38.5816, -121.4944, ['sacramento']),
  LocalCity('sea', 'Seattle, WA', 47.6062, -122.3321, ['seattle', 'tacoma']),
  LocalCity('pdx', 'Portland, OR', 45.5152, -122.6784, ['portland']),
];

const _news = StationKind.news, _sports = StationKind.sports;

const kLocalStations = <LocalStation>[
  // ---- New York
  LocalStation('nyc', 'WCBS', 'CBS', 2, 'CBS New York', aliases: ['cbs new york']),
  LocalStation('nyc', 'WNBC', 'NBC', 4, 'NBC New York'),
  LocalStation('nyc', 'WNYW', 'FOX', 5, 'FOX 5 New York'),
  LocalStation('nyc', 'WABC', 'ABC', 7, 'ABC 7 New York', aliases: ['abc 7 ny', 'abc 7 nyc']),
  LocalStation('nyc', 'WWOR', 'MyNetworkTV', 9, 'My9', aliases: ['my 9', 'my 9 ny', 'my 9 new york']),
  LocalStation('nyc', 'WPIX', 'CW', 11, 'PIX11', aliases: ['pix 11', 'pix']),
  LocalStation('nyc', 'WNET', 'PBS', 13, 'THIRTEEN', aliases: ['thirteen']),
  LocalStation('nyc', 'WLIW', 'PBS', 21, 'WLIW21'),
  LocalStation('nyc', 'WXTV', 'Univision', 41, 'Univision 41'),
  LocalStation('nyc', 'WNJU', 'Telemundo', 47, 'Telemundo 47', aliases: ['telemundo 47']),
  LocalStation('nyc', 'WNJN', 'PBS', 50, 'NJ PBS', at: (40.8259, -74.2090), aliases: ['nj pbs', 'njpbs', 'njtv', 'new jersey pbs']),
  LocalStation('nyc', 'WLNY', '', 55, 'WLNY TV 10/55'),
  LocalStation('nyc', 'WFUT', 'UniMás', 68, 'UniMás 68'),
  LocalStation('nyc', 'WPXN', 'ION', 31, 'ION New York'),
  LocalStation('nyc', 'WRNN', '', 48, 'WRNN'),
  LocalStation('nyc', 'WMBC', '', 63, 'WMBC'),
  LocalStation('nyc', '', '', 0, 'News 12 New Jersey', kind: _news, at: (40.5187, -74.4121), aliases: ['~news 12 new jersey', '~news 12 nj', '~news 12 jersey']),
  LocalStation('nyc', '', '', 0, 'News 12 Long Island', kind: _news, at: (40.8232, -73.4687), aliases: ['~news 12 long island', '~news 12 li']),
  LocalStation('nyc', '', '', 0, 'News 12 Westchester', kind: _news, at: (41.0340, -73.7629), aliases: ['~news 12 westchester']),
  LocalStation('nyc', '', '', 0, 'News 12 The Bronx', kind: _news, at: (40.8448, -73.8648), aliases: ['~news 12 bronx']),
  LocalStation('nyc', '', '', 0, 'News 12 Brooklyn', kind: _news, at: (40.6782, -73.9442), aliases: ['~news 12 brooklyn']),
  LocalStation('nyc', '', '', 0, 'News 12 Hudson Valley', kind: _news, at: (41.2709, -73.7776), aliases: ['~news 12 hudson valley']),
  LocalStation('nyc', '', '', 0, 'News 12 Connecticut', kind: _news, at: (41.1177, -73.4082), aliases: ['~news 12 connecticut', '~news 12 ct']),
  LocalStation('nyc', '', '', 0, 'News 12 New York', kind: _news, aliases: ['=news 12', '~news 12 new york', '~news 12 ny']),
  LocalStation('nyc', '', '', 0, 'Spectrum News NY1', kind: _news, aliases: ['ny 1', 'spectrum news ny 1', 'spectrum news ny']),
  LocalStation('nyc', '', '', 0, 'SNY', kind: _sports, aliases: ['sny', 'sportsnet new york', 'sportsnet ny']),
  LocalStation('nyc', '', '', 0, 'MSG', kind: _sports, aliases: ['=msg', 'msg network', 'madison square garden network']),
  LocalStation('nyc', '', '', 0, 'MSG Sportsnet', kind: _sports, aliases: ['msg sportsnet', 'msg 2', 'msg plus', 'msgsn']),
  LocalStation('nyc', '', '', 0, 'YES Network', kind: _sports, aliases: ['yes network', '=yes']),

  // ---- Philadelphia (and Trenton)
  LocalStation('phl', 'KYW', 'CBS', 3, 'CBS Philadelphia', aliases: ['cbs 3 philadelphia', 'cbs philadelphia']),
  LocalStation('phl', 'WPVI', 'ABC', 6, '6abc', aliases: ['6 abc', 'abc 6 philadelphia']),
  LocalStation('phl', 'WCAU', 'NBC', 10, 'NBC10 Philadelphia'),
  LocalStation('phl', 'WHYY', 'PBS', 12, 'WHYY'),
  LocalStation('phl', 'WPHL', '', 17, 'PHL17', aliases: ['phl 17']),
  LocalStation('phl', 'WTXF', 'FOX', 29, 'FOX 29 Philadelphia'),
  LocalStation('phl', 'WNJT', 'PBS', 52, 'NJ PBS (Trenton)', at: _trenton),
  LocalStation('phl', 'WPSG', 'CW', 57, 'CW Philly', aliases: ['cw philly', 'philly 57']),
  LocalStation('phl', 'WPPX', 'ION', 61, 'ION Philadelphia'),
  LocalStation('phl', 'WWSI', 'Telemundo', 62, 'Telemundo 62', aliases: ['telemundo 62']),
  LocalStation('phl', 'WUVP', 'Univision', 65, 'Univision 65', aliases: ['univision 65']),
  LocalStation('phl', '', '', 0, 'NBC Sports Philadelphia', kind: _sports, aliases: [
    'nbc sports philadelphia', 'nbcs philadelphia', 'nbc sports philly', 'nbcsp', 'nbc sports philadelphia plus'
  ]),

  // ---- Boston
  LocalStation('bos', 'WGBH', 'PBS', 2, 'GBH 2', aliases: ['gbh']),
  LocalStation('bos', 'WBZ', 'CBS', 4, 'WBZ CBS Boston', aliases: ['cbs boston']),
  LocalStation('bos', 'WCVB', 'ABC', 5, 'WCVB Channel 5'),
  LocalStation('bos', 'WBTS', 'NBC', 10, 'NBC10 Boston', aliases: ['nbc boston', 'nbc 10 boston']),
  LocalStation('bos', 'WFXT', 'FOX', 25, 'Boston 25', aliases: ['boston 25']),
  LocalStation('bos', 'WUNI', 'Univision', 27, 'Univision Boston'),
  LocalStation('bos', 'WSBK', '', 38, 'TV38', aliases: ['tv 38']),
  LocalStation('bos', 'WGBX', 'PBS', 44, 'GBH 44', aliases: ['gbh 44']),
  LocalStation('bos', 'WLVI', 'CW', 56, 'CW Boston', aliases: ['cw boston']),
  LocalStation('bos', 'WNEU', 'Telemundo', 60, 'Telemundo Boston'),
  LocalStation('bos', 'WBPX', 'ION', 68, 'ION Boston'),
  LocalStation('bos', '', '', 0, 'NECN', kind: _news, aliases: ['necn', 'new england cable news']),
  LocalStation('bos', '', '', 0, 'NESN', kind: _sports, aliases: ['nesn']),
  LocalStation('bos', '', '', 0, 'NBC Sports Boston', kind: _sports, aliases: ['nbc sports boston', 'nbcs boston', 'nbcsb']),

  // ---- Providence
  LocalStation('pvd', 'WLNE', 'ABC', 6, 'ABC6 Providence'),
  LocalStation('pvd', 'WJAR', 'NBC', 10, 'NBC 10 WJAR'),
  LocalStation('pvd', 'WPRI', 'CBS', 12, 'WPRI 12'),
  LocalStation('pvd', 'WNAC', 'FOX', 64, 'FOX Providence'),
  LocalStation('pvd', 'WSBE', 'PBS', 36, 'Rhode Island PBS', aliases: ['rhode island pbs']),

  // ---- Hartford / New Haven
  LocalStation('hfd', 'WFSB', 'CBS', 3, 'WFSB Channel 3'),
  LocalStation('hfd', 'WTNH', 'ABC', 8, 'News 8 WTNH'),
  LocalStation('hfd', 'WCCT', 'CW', 20, 'CW20'),
  LocalStation('hfd', 'WEDH', 'PBS', 24, 'CPTV', aliases: ['cptv', 'connecticut public']),
  LocalStation('hfd', 'WVIT', 'NBC', 30, 'NBC Connecticut', aliases: ['nbc connecticut']),
  LocalStation('hfd', 'WTIC', 'FOX', 61, 'FOX 61', aliases: ['fox 61']),

  // ---- Washington
  LocalStation('dc', 'WRC', 'NBC', 4, 'NBC4 Washington', weakCall: true),
  LocalStation('dc', 'WTTG', 'FOX', 5, 'FOX 5 DC'),
  LocalStation('dc', 'WJLA', 'ABC', 7, 'ABC 7 WJLA'),
  LocalStation('dc', 'WUSA', 'CBS', 9, 'WUSA9'),
  LocalStation('dc', 'WFDC', 'Univision', 14, 'Univision Washington'),
  LocalStation('dc', 'WDCA', 'MyNetworkTV', 20, 'Fox 5 Plus'),
  LocalStation('dc', 'WETA', 'PBS', 26, 'WETA'),
  LocalStation('dc', 'WHUT', 'PBS', 32, 'WHUT Howard'),
  LocalStation('dc', 'WZDC', 'Telemundo', 44, 'Telemundo Washington'),
  LocalStation('dc', 'WDCW', 'CW', 50, 'DC50', aliases: ['dc 50']),
  LocalStation('dc', 'WPXW', 'ION', 66, 'ION Washington'),
  LocalStation('dc', '', '', 0, 'Monumental Sports Network', kind: _sports, aliases: ['monumental sports', 'nbc sports washington', 'nbcs washington']),
  LocalStation('dc', '', '', 0, 'MASN', kind: _sports, aliases: ['masn', 'mid atlantic sports']),

  // ---- Baltimore
  LocalStation('bal', 'WMAR', 'ABC', 2, 'WMAR 2'),
  LocalStation('bal', 'WBAL', 'NBC', 11, 'WBAL 11'),
  LocalStation('bal', 'WJZ', 'CBS', 13, 'WJZ 13', aliases: ['cbs baltimore']),
  LocalStation('bal', 'WUTB', 'MyNetworkTV', 24, 'MyTV Baltimore'),
  LocalStation('bal', 'WBFF', 'FOX', 45, 'FOX45'),
  LocalStation('bal', 'WNUV', 'CW', 54, 'CW Baltimore'),
  LocalStation('bal', 'WMPB', 'PBS', 67, 'Maryland Public Television', aliases: ['maryland public television']),

  // ---- Pittsburgh
  LocalStation('pit', 'KDKA', 'CBS', 2, 'KDKA 2'),
  LocalStation('pit', 'WTAE', 'ABC', 4, 'WTAE 4'),
  LocalStation('pit', 'WPXI', 'NBC', 11, 'WPXI 11'),
  LocalStation('pit', 'WQED', 'PBS', 13, 'WQED'),
  LocalStation('pit', 'WPCW', 'CW', 19, 'Pittsburgh CW'),
  LocalStation('pit', 'WPNT', 'MyNetworkTV', 22, 'MyTV Pittsburgh'),
  LocalStation('pit', 'WPGH', 'FOX', 53, 'FOX 53'),
  LocalStation('pit', '', '', 0, 'SportsNet Pittsburgh', kind: _sports, aliases: ['sportsnet pittsburgh', 'att sportsnet pittsburgh', 'root sports pittsburgh']),

  // ---- Cleveland
  LocalStation('cle', 'WKYC', 'NBC', 3, 'WKYC 3'),
  LocalStation('cle', 'WEWS', 'ABC', 5, 'News 5 Cleveland'),
  LocalStation('cle', 'WJW', 'FOX', 8, 'FOX 8 Cleveland'),
  LocalStation('cle', 'WOIO', 'CBS', 19, '19 News'),
  LocalStation('cle', 'WVIZ', 'PBS', 25, 'Ideastream WVIZ'),
  LocalStation('cle', 'WUAB', '', 43, 'WUAB 43'),

  // ---- Detroit
  LocalStation('det', 'WJBK', 'FOX', 2, 'FOX 2 Detroit'),
  LocalStation('det', 'WDIV', 'NBC', 4, 'Local 4 WDIV'),
  LocalStation('det', 'WXYZ', 'ABC', 7, 'WXYZ 7'),
  LocalStation('det', 'CBET', 'CBC', 9, 'CBC Windsor'),
  LocalStation('det', 'WMYD', '', 20, 'TV20 Detroit'),
  LocalStation('det', 'WKBD', '', 50, 'WKBD 50'),
  LocalStation('det', 'WTVS', 'PBS', 56, 'Detroit PBS', aliases: ['detroit pbs']),
  LocalStation('det', 'WWJ', 'CBS', 62, 'CBS Detroit', aliases: ['cbs detroit']),

  // ---- Chicago
  LocalStation('chi', 'WBBM', 'CBS', 2, 'CBS Chicago'),
  LocalStation('chi', 'WMAQ', 'NBC', 5, 'NBC 5 Chicago'),
  LocalStation('chi', 'WLS', 'ABC', 7, 'ABC 7 Chicago'),
  LocalStation('chi', 'WGN', 'CW', 9, 'WGN 9', not: ['america', 'radio']),
  LocalStation('chi', 'WTTW', 'PBS', 11, 'WTTW'),
  LocalStation('chi', 'WCIU', '', 26, 'The U (WCIU)'),
  LocalStation('chi', 'WFLD', 'FOX', 32, 'FOX 32 Chicago'),
  LocalStation('chi', 'WCPX', 'ION', 38, 'ION Chicago'),
  LocalStation('chi', 'WSNS', 'Telemundo', 44, 'Telemundo Chicago'),
  LocalStation('chi', 'WPWR', 'MyNetworkTV', 50, 'My50 Chicago', aliases: ['my 50']),
  LocalStation('chi', 'WXFT', 'UniMás', 60, 'UniMás Chicago'),
  LocalStation('chi', 'WGBO', 'Univision', 66, 'Univision Chicago'),
  LocalStation('chi', '', '', 0, 'Marquee Sports Network', kind: _sports, aliases: ['marquee sports', 'marquee']),
  LocalStation('chi', '', '', 0, 'Chicago Sports Network', kind: _sports, aliases: ['chicago sports network', 'chsn', 'nbc sports chicago', 'nbcs chicago']),

  // ---- Minneapolis
  LocalStation('min', 'KTCA', 'PBS', 2, 'TPT', aliases: ['tpt', 'twin cities pbs']),
  LocalStation('min', 'WCCO', 'CBS', 4, 'WCCO 4'),
  LocalStation('min', 'KSTP', 'ABC', 5, 'KSTP 5'),
  LocalStation('min', 'KMSP', 'FOX', 9, 'FOX 9'),
  LocalStation('min', 'KARE', 'NBC', 11, 'KARE 11'),
  LocalStation('min', 'WUCW', 'CW', 23, 'CW Twin Cities'),
  LocalStation('min', 'WFTC', 'MyNetworkTV', 29, 'FOX 9+'),
  LocalStation('min', 'KSTC', '', 45, '45TV'),

  // ---- St. Louis
  LocalStation('stl', 'KTVI', 'FOX', 2, 'FOX 2 St. Louis'),
  LocalStation('stl', 'KMOV', 'CBS', 4, 'KMOV 4'),
  LocalStation('stl', 'KSDK', 'NBC', 5, 'KSDK 5'),
  LocalStation('stl', 'KETC', 'PBS', 9, 'Nine PBS', aliases: ['nine pbs']),
  LocalStation('stl', 'KPLR', 'CW', 11, 'KPLR 11'),
  LocalStation('stl', 'KDNL', 'ABC', 30, 'ABC 30 St. Louis'),

  // ---- Atlanta
  LocalStation('atl', 'WSB', 'ABC', 2, 'WSB-TV 2', not: ['radio']),
  LocalStation('atl', 'WAGA', 'FOX', 5, 'FOX 5 Atlanta'),
  LocalStation('atl', 'WGTV', 'PBS', 8, 'GPB', aliases: ['gpb', 'georgia public broadcasting']),
  LocalStation('atl', 'WXIA', 'NBC', 11, '11Alive', aliases: ['11 alive']),
  LocalStation('atl', 'WPCH', 'CW', 17, 'Peachtree TV', aliases: ['peachtree tv']),
  LocalStation('atl', 'WPBA', 'PBS', 30, 'PBA30'),
  LocalStation('atl', 'WATL', 'MyNetworkTV', 36, 'MyATL', aliases: ['my atl']),
  LocalStation('atl', 'WANF', 'CBS', 46, 'Atlanta News First', aliases: ['atlanta news first']),
  LocalStation('atl', 'WUPA', '', 69, 'WUPA 69'),

  // ---- Charlotte
  LocalStation('clt', 'WBTV', 'CBS', 3, 'WBTV 3'),
  LocalStation('clt', 'WSOC', 'ABC', 9, 'WSOC 9'),
  LocalStation('clt', 'WCNC', 'NBC', 36, 'WCNC 36'),
  LocalStation('clt', 'WTVI', 'PBS', 42, 'PBS Charlotte'),
  LocalStation('clt', 'WJZY', 'FOX', 46, 'FOX 46 Charlotte'),
  LocalStation('clt', 'WMYT', 'MyNetworkTV', 55, 'My Charlotte'),

  // ---- Nashville
  LocalStation('bna', 'WKRN', 'ABC', 2, 'News 2 WKRN'),
  LocalStation('bna', 'WSMV', 'NBC', 4, 'WSMV 4'),
  LocalStation('bna', 'WTVF', 'CBS', 5, 'NewsChannel 5'),
  LocalStation('bna', 'WNPT', 'PBS', 8, 'Nashville PBS'),
  LocalStation('bna', 'WZTV', 'FOX', 17, 'FOX 17 Nashville'),
  LocalStation('bna', 'WNAB', 'CW', 58, 'CW58'),

  // ---- Miami / Fort Lauderdale
  LocalStation('mia', 'WPBT', 'PBS', 2, 'South Florida PBS'),
  LocalStation('mia', 'WFOR', 'CBS', 4, 'CBS Miami', aliases: ['cbs miami']),
  LocalStation('mia', 'WTVJ', 'NBC', 6, 'NBC 6 South Florida'),
  LocalStation('mia', 'WSVN', 'FOX', 7, '7News WSVN'),
  LocalStation('mia', 'WPLG', 'ABC', 10, 'Local 10'),
  LocalStation('mia', 'WLRN', 'PBS', 17, 'WLRN'),
  LocalStation('mia', 'WLTV', 'Univision', 23, 'Univision 23'),
  LocalStation('mia', 'WBFS', 'MyNetworkTV', 33, 'My33'),
  LocalStation('mia', 'WPXM', 'ION', 35, 'ION Miami'),
  LocalStation('mia', 'WSFL', 'CW', 39, 'CW Miami'),
  LocalStation('mia', 'WSCV', 'Telemundo', 51, 'Telemundo 51', aliases: ['telemundo 51']),
  LocalStation('mia', 'WAMI', 'UniMás', 69, 'UniMás Miami'),

  // ---- Tampa
  LocalStation('tpa', 'WEDU', 'PBS', 3, 'WEDU'),
  LocalStation('tpa', 'WFLA', 'NBC', 8, 'News Channel 8'),
  LocalStation('tpa', 'WTSP', 'CBS', 10, '10 Tampa Bay'),
  LocalStation('tpa', 'WTVT', 'FOX', 13, 'FOX 13 Tampa Bay'),
  LocalStation('tpa', 'WFTS', 'ABC', 28, 'ABC Action News'),
  LocalStation('tpa', 'WMOR', '', 32, 'WMOR 32'),
  LocalStation('tpa', 'WTTA', '', 38, 'WTTA 38'),
  LocalStation('tpa', 'WTOG', 'CW', 44, 'CW44'),
  LocalStation('tpa', '', '', 0, 'Spectrum Bay News 9', kind: _news, aliases: ['bay news 9']),

  // ---- Orlando
  LocalStation('orl', 'WESH', 'NBC', 2, 'WESH 2'),
  LocalStation('orl', 'WKMG', 'CBS', 6, 'News 6 WKMG'),
  LocalStation('orl', 'WFTV', 'ABC', 9, 'WFTV 9'),
  LocalStation('orl', 'WKCF', 'CW', 18, 'CW18'),
  LocalStation('orl', 'WUCF', 'PBS', 24, 'WUCF'),
  LocalStation('orl', 'WRDQ', '', 27, 'WRDQ 27'),
  LocalStation('orl', 'WOFL', 'FOX', 35, 'FOX 35 Orlando'),
  LocalStation('orl', '', '', 0, 'Spectrum News 13', kind: _news, aliases: ['spectrum news 13', 'news 13 orlando']),

  // ---- Houston
  LocalStation('hou', 'KPRC', 'NBC', 2, 'KPRC 2'),
  LocalStation('hou', 'KUHT', 'PBS', 8, 'Houston Public Media'),
  LocalStation('hou', 'KHOU', 'CBS', 11, 'KHOU 11'),
  LocalStation('hou', 'KTRK', 'ABC', 13, 'ABC13 Houston'),
  LocalStation('hou', 'KTXH', 'MyNetworkTV', 20, 'My20 Houston'),
  LocalStation('hou', 'KRIV', 'FOX', 26, 'FOX 26 Houston'),
  LocalStation('hou', 'KIAH', 'CW', 39, 'CW39'),
  LocalStation('hou', 'KXLN', 'Univision', 45, 'Univision 45'),
  LocalStation('hou', 'KTMD', 'Telemundo', 47, 'Telemundo Houston'),
  LocalStation('hou', 'KFTH', 'UniMás', 67, 'UniMás Houston'),
  LocalStation('hou', '', '', 0, 'Space City Home Network', kind: _sports, aliases: ['space city home network', 'schn', 'att sportsnet southwest']),

  // ---- Dallas–Fort Worth
  LocalStation('dfw', 'KDFW', 'FOX', 4, 'FOX 4 Dallas'),
  LocalStation('dfw', 'KXAS', 'NBC', 5, 'NBC 5 DFW'),
  LocalStation('dfw', 'WFAA', 'ABC', 8, 'WFAA 8'),
  LocalStation('dfw', 'KTVT', 'CBS', 11, 'CBS Texas', aliases: ['cbs texas']),
  LocalStation('dfw', 'KERA', 'PBS', 13, 'KERA'),
  LocalStation('dfw', 'KTXA', '', 21, 'TXA 21', aliases: ['txa 21']),
  LocalStation('dfw', 'KUVN', 'Univision', 23, 'Univision 23 Dallas'),
  LocalStation('dfw', 'KDFI', 'MyNetworkTV', 27, 'MyNetwork 27 Dallas'),
  LocalStation('dfw', 'KDAF', 'CW', 33, 'CW33'),
  LocalStation('dfw', 'KXTX', 'Telemundo', 39, 'Telemundo Dallas'),
  LocalStation('dfw', 'KSTR', 'UniMás', 49, 'UniMás Dallas'),

  // ---- Phoenix
  LocalStation('phx', 'KTVK', '', 3, '3TV Arizona', aliases: ['3 tv arizona']),
  LocalStation('phx', 'KPHO', 'CBS', 5, 'CBS 5 Arizona'),
  LocalStation('phx', 'KAET', 'PBS', 8, 'Arizona PBS', aliases: ['arizona pbs']),
  LocalStation('phx', 'KSAZ', 'FOX', 10, 'FOX 10 Phoenix'),
  LocalStation('phx', 'KPNX', 'NBC', 12, '12News'),
  LocalStation('phx', 'KNXV', 'ABC', 15, 'ABC15 Arizona'),
  LocalStation('phx', 'KTVW', 'Univision', 33, 'Univision Arizona'),
  LocalStation('phx', 'KTAZ', 'Telemundo', 39, 'Telemundo Arizona'),
  LocalStation('phx', 'KUTP', 'MyNetworkTV', 45, 'FOX 10 Xtra'),
  LocalStation('phx', 'KASW', 'CW', 61, 'CW Phoenix'),

  // ---- Denver
  LocalStation('den', 'KWGN', 'CW', 2, 'Denver CW'),
  LocalStation('den', 'KCNC', 'CBS', 4, 'CBS Colorado', aliases: ['cbs colorado']),
  LocalStation('den', 'KRMA', 'PBS', 6, 'Rocky Mountain PBS', aliases: ['rocky mountain pbs']),
  LocalStation('den', 'KMGH', 'ABC', 7, 'Denver7'),
  LocalStation('den', 'KUSA', 'NBC', 9, '9News', aliases: ['9 news denver']),
  LocalStation('den', 'KTVD', 'MyNetworkTV', 20, 'My20 Denver'),
  LocalStation('den', 'KDEN', 'Telemundo', 25, 'Telemundo Denver'),
  LocalStation('den', 'KDVR', 'FOX', 31, 'FOX31 Denver'),
  LocalStation('den', '', '', 0, 'Altitude Sports', kind: _sports, aliases: ['altitude sports', 'altitude']),

  // ---- Las Vegas
  LocalStation('las', 'KSNV', 'NBC', 3, 'News 3 Las Vegas'),
  LocalStation('las', 'KVVU', 'FOX', 5, 'FOX 5 Vegas'),
  LocalStation('las', 'KLAS', 'CBS', 8, '8 News Now', aliases: ['8 news now']),
  LocalStation('las', 'KLVX', 'PBS', 10, 'Vegas PBS', aliases: ['vegas pbs']),
  LocalStation('las', 'KTNV', 'ABC', 13, '13 Action News'),
  LocalStation('las', 'KVCW', 'CW', 33, 'CW Las Vegas'),

  // ---- Los Angeles
  LocalStation('la', 'KCBS', 'CBS', 2, 'CBS Los Angeles', aliases: ['cbs la']),
  LocalStation('la', 'KNBC', 'NBC', 4, 'NBC4 Los Angeles', aliases: ['nbc la']),
  LocalStation('la', 'KTLA', 'CW', 5, 'KTLA 5'),
  LocalStation('la', 'KABC', 'ABC', 7, 'ABC7 Los Angeles', aliases: ['abc la']),
  LocalStation('la', 'KCAL', '', 9, 'KCAL 9'),
  LocalStation('la', 'KTTV', 'FOX', 11, 'FOX 11 Los Angeles', aliases: ['fox la']),
  LocalStation('la', 'KCOP', 'MyNetworkTV', 13, 'FOX 11 Plus', aliases: ['my 13']),
  LocalStation('la', 'KCET', '', 28, 'KCET'),
  LocalStation('la', 'KPXN', 'ION', 30, 'ION Los Angeles'),
  LocalStation('la', 'KMEX', 'Univision', 34, 'Univision 34'),
  LocalStation('la', 'KFTR', 'UniMás', 46, 'UniMás Los Angeles'),
  LocalStation('la', 'KOCE', 'PBS', 50, 'PBS SoCal', aliases: ['pbs socal']),
  LocalStation('la', 'KVEA', 'Telemundo', 52, 'Telemundo 52', aliases: ['telemundo 52']),
  LocalStation('la', 'KDOC', '', 56, 'KDOC 56'),
  LocalStation('la', 'KLCS', 'PBS', 58, 'KLCS'),
  LocalStation('la', '', '', 0, 'Spectrum News 1 SoCal', kind: _news, aliases: ['=spectrum news 1', 'spectrum news 1 socal', 'spectrum news 1 southern california']),
  LocalStation('la', '', '', 0, 'Spectrum SportsNet', kind: _sports, aliases: ['=spectrum sportsnet', 'spectrum sportsnet lakers', 'spectrum sports net']),
  LocalStation('la', '', '', 0, 'SportsNet LA', kind: _sports, aliases: ['sportsnet la', 'spectrum sportsnet la']),
  LocalStation('la', '', '', 0, 'FanDuel Sports Network SoCal', kind: _sports, aliases: [
    'fanduel sports network socal', 'fanduel sports socal', 'bally sports socal', 'fanduel sports network west', 'bally sports west'
  ]),

  // ---- San Diego
  LocalStation('sd', 'KFMB', 'CBS', 8, 'CBS 8 San Diego'),
  LocalStation('sd', 'KGTV', 'ABC', 10, 'ABC 10News', aliases: ['10 news san diego']),
  LocalStation('sd', 'KPBS', 'PBS', 15, 'KPBS'),
  LocalStation('sd', 'KNSD', 'NBC', 39, 'NBC 7 San Diego'),
  LocalStation('sd', 'KUSI', '', 51, 'KUSI'),
  LocalStation('sd', 'KSWB', 'FOX', 69, 'FOX 5 San Diego'),

  // ---- San Francisco Bay Area
  LocalStation('sf', 'KTVU', 'FOX', 2, 'KTVU FOX 2'),
  LocalStation('sf', 'KRON', 'CW', 4, 'KRON 4'),
  LocalStation('sf', 'KPIX', 'CBS', 5, 'KPIX 5', aliases: ['cbs bay area']),
  LocalStation('sf', 'KGO', 'ABC', 7, 'ABC7 Bay Area', not: ['radio']),
  LocalStation('sf', 'KQED', 'PBS', 9, 'KQED'),
  LocalStation('sf', 'KNTV', 'NBC', 11, 'NBC Bay Area', aliases: ['nbc bay area']),
  LocalStation('sf', 'KDTV', 'Univision', 14, 'Univision 14'),
  LocalStation('sf', 'KICU', '', 36, 'KICU 36'),
  LocalStation('sf', 'KBCW', '', 44, 'KBCW 44'),
  LocalStation('sf', 'KSTS', 'Telemundo', 48, 'Telemundo 48', aliases: ['telemundo 48']),
  LocalStation('sf', '', '', 0, 'NBC Sports Bay Area', kind: _sports, aliases: ['nbc sports bay area', 'nbcs bay area', 'nbcsba']),
  LocalStation('sf', '', '', 0, 'NBC Sports California', kind: _sports, aliases: ['nbc sports california', 'nbcs california']),

  // ---- Sacramento
  LocalStation('sac', 'KCRA', 'NBC', 3, 'KCRA 3'),
  LocalStation('sac', 'KVIE', 'PBS', 6, 'KVIE'),
  LocalStation('sac', 'KXTV', 'ABC', 10, 'ABC10'),
  LocalStation('sac', 'KOVR', 'CBS', 13, 'CBS13 Sacramento'),
  LocalStation('sac', 'KMAX', '', 31, 'KMAX 31'),
  LocalStation('sac', 'KTXL', 'FOX', 40, 'FOX40'),
  LocalStation('sac', 'KQCA', 'MyNetworkTV', 58, 'My58'),

  // ---- Seattle
  LocalStation('sea', 'KOMO', 'ABC', 4, 'KOMO 4'),
  LocalStation('sea', 'KING', 'NBC', 5, 'KING 5', weakCall: true),
  LocalStation('sea', 'KIRO', 'CBS', 7, 'KIRO 7'),
  LocalStation('sea', 'KCTS', 'PBS', 9, 'Cascade PBS', aliases: ['cascade pbs']),
  LocalStation('sea', 'KSTW', '', 11, 'Seattle\'s 11'),
  LocalStation('sea', 'KCPQ', 'FOX', 13, 'FOX 13 Seattle'),
  LocalStation('sea', 'KONG', '', 16, 'KONG 16', weakCall: true),
  LocalStation('sea', 'KZJO', '', 22, 'FOX 13+'),
  LocalStation('sea', '', '', 0, 'Root Sports Northwest', kind: _sports, aliases: ['root sports northwest', 'root sports nw', 'root sports']),

  // ---- Portland
  LocalStation('pdx', 'KATU', 'ABC', 2, 'KATU 2'),
  LocalStation('pdx', 'KOIN', 'CBS', 6, 'KOIN 6'),
  LocalStation('pdx', 'KGW', 'NBC', 8, 'KGW 8'),
  LocalStation('pdx', 'KOPB', 'PBS', 10, 'OPB', aliases: ['opb', 'oregon public broadcasting']),
  LocalStation('pdx', 'KPTV', 'FOX', 12, 'FOX 12 Oregon'),
  LocalStation('pdx', 'KPDX', 'MyNetworkTV', 49, 'KPDX 49'),
];

LocalCity? localCityById(String id) => _cityById[id];
final _cityById = {for (final c in kLocalCities) c.id: c};

/// Great-circle distance in miles.
double milesBetween(double lat1, double lon1, double lat2, double lon2) {
  const r = 3958.8;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLon = rad(lon2 - lon1);
  final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
}

(double, double) stationLocation(LocalStation s) {
  if (s.at case final at?) return at;
  final c = _cityById[s.market]!;
  return (c.lat, c.lon);
}

/// For each picked city (in the order given), the stations (indexes into
/// [kLocalStations]) within [radius] miles. A station near several picked
/// cities is listed under the closest. Broadcast stations by channel
/// number, then news, then sports.
List<(LocalCity, List<int>)> stationsNear(List<String> cityIds, int radius) {
  final cities = cityIds.map((id) => _cityById[id]).whereType<LocalCity>().toList();
  if (cities.isEmpty) return const [];
  final byCity = [for (final _ in cities) <(int, double)>[]];
  for (var i = 0; i < kLocalStations.length; i++) {
    final (lat, lon) = stationLocation(kLocalStations[i]);
    var best = -1;
    var bestD = double.infinity;
    for (var c = 0; c < cities.length; c++) {
      final d = milesBetween(cities[c].lat, cities[c].lon, lat, lon);
      if (d <= radius && d < bestD) {
        best = c;
        bestD = d;
      }
    }
    if (best >= 0) byCity[best].add((i, bestD));
  }
  return [
    for (var c = 0; c < cities.length; c++)
      (
        cities[c],
        [for (final (i, _) in byCity[c]) i]..sort((a, b) {
            final x = kLocalStations[a], y = kLocalStations[b];
            var r = x.kind.index.compareTo(y.kind.index);
            if (r != 0) return r;
            r = x.dial.compareTo(y.dial);
            if (r != 0) return r;
            return x.name.compareTo(y.name);
          }),
      ),
  ];
}

// ---------------------------------------------------------------- matching

const _fold = {'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'í': 'i', 'ó': 'o', 'ö': 'o', 'ú': 'u', 'ü': 'u', 'ñ': 'n', 'ç': 'c'};

/// Lowercase words, accents folded, letters and digits split apart
/// ("PIX11" -> pix 11, "6ABC" -> 6 abc), "+" read as "plus".
List<String> localWords(String s) {
  final out = <String>[];
  final b = StringBuffer();
  var kind = 0; // 0 none, 1 letter, 2 digit
  void flush() {
    if (b.isNotEmpty) out.add(b.toString());
    b.clear();
    kind = 0;
  }

  for (final r in s.runes) {
    var ch = String.fromCharCode(r).toLowerCase();
    ch = _fold[ch] ?? ch;
    final c = ch.codeUnitAt(0);
    final k = ch.length == 1 && c >= 97 && c <= 122
        ? 1
        : ch.length == 1 && c >= 48 && c <= 57
            ? 2
            : 0;
    if (k == 0) {
      flush();
      if (ch == '+') out.add('plus');
      continue;
    }
    if (kind != 0 && k != kind) flush();
    b.write(ch);
    kind = k;
  }
  flush();
  return out;
}

const _quality = {'hd', 'fhd', 'uhd', 'sd', 'hevc', 'h', '265', '264', '4k', 'k', '1080', '720', 'p', 'fps', 'raw', 'backup', 'east', 'alt'};
final _prefixSep = RegExp(r'[:|]');

/// A channel name without country prefix ("US:") or quality tags, as words.
List<String> _baseWords(String name) {
  var n = name;
  final i = n.indexOf(_prefixSep);
  if (i > 0 && i <= 8 && i < n.length - 1) n = n.substring(i + 1);
  final w = localWords(n);
  while (w.isNotEmpty && (w.first == 'us' || w.first == 'usa')) {
    w.removeAt(0);
  }
  while (w.isNotEmpty && _quality.contains(w.last)) {
    w.removeLast();
  }
  return w;
}

/// Channels that carry a station's name but aren't its live feed.
final _skip = RegExp(r'\b(radio|newsradio|replays?|vault|highlights|fm)\b', caseSensitive: false);

/// Event channels ("Knicks vs Celtics") aren't locals.
final _event = RegExp(r'\s(vs\.?|v|at|@)\s', caseSensitive: false);

const _networkWords = {
  'abc': 'ABC',
  'nbc': 'NBC',
  'cbs': 'CBS',
  'fox': 'FOX',
  'cw': 'CW',
  'pbs': 'PBS',
  'telemundo': 'Telemundo',
  'univision': 'Univision',
  'unimas': 'UniMás',
  'ion': 'ION',
  'mynetworktv': 'MyNetworkTV',
  'cbc': 'CBC',
};

/// "Binghamton, NY", "Buffalo, NY": the city before a state abbreviation.
final _cityState = RegExp(r'([^,:|()\[\]]+),\s*[A-Za-z]{2}\b');

/// Call signs in capitals (WNET, WNLO-DT), as in the Go guide matcher.
final _callRe = RegExp(r'\b([WK][A-Z]{3})(?:-?(?:DT|TV|LD|CD|CA)\d*)?\b');

/// All-caps words that look like call signs but aren't.
const _callStop = {
  'KIDS', 'KING', 'KISS', 'KICK', 'KIND', 'KEEP', 'KILL', 'KNOW', 'WILD', 'WEST', 'WIFE', 'WORK', 'WEEK', 'WILL', 'WAVE', 'WIND', //
  'WINE', 'WISE', 'WOOD', 'WORD', 'WALL', 'WALK', 'WARS', 'WASH', 'WAYS', 'WHAT', 'WHEN', 'WITH', 'WIRE', 'WOLF', 'WEAR', 'WISH',
  'WAIT', 'WAKE', 'WARM', 'WELL', 'WHIP', 'WIDE', 'WING', 'WINS', 'KART', 'KEYS', 'KNOT', 'WNBA',
};

/// With these a "network + city" name is something else ("NBC Sports Boston").
const _notStation = {'sports', 'sport', 'sportsnet', 'deportes', 'business', 'kids', 'weather', 'radio', 'golf'};

class _Phrase {
  _Phrase(this.words, this.target, {this.exact = false});
  final List<String> words;
  final int target;
  final bool exact;
}

/// Phrases indexed by first word; [longestAt] finds the longest one there.
class _Phrases {
  final _byFirst = <String, List<_Phrase>>{};

  void add(_Phrase p) {
    if (p.words.isNotEmpty) (_byFirst[p.words.first] ??= []).add(p);
  }

  _Phrase? longestAt(List<String> w, int i) {
    _Phrase? best;
    for (final p in _byFirst[w[i]] ?? const <_Phrase>[]) {
      if (p.exact || i + p.words.length > w.length) continue;
      if (best != null && p.words.length <= best.words.length) continue;
      var ok = true;
      for (var k = 1; k < p.words.length && ok; k++) {
        ok = w[i + k] == p.words[k];
      }
      if (ok) best = p;
    }
    return best;
  }

  /// Longest phrase anywhere in [w] (ties: the earliest).
  _Phrase? longestIn(List<String> w) {
    _Phrase? best;
    for (var i = 0; i < w.length; i++) {
      final p = longestAt(w, i);
      if (p != null && (best == null || p.words.length > best.words.length)) best = p;
    }
    return best;
  }

  /// First phrase in [w], by position.
  _Phrase? firstIn(List<String> w) {
    for (var i = 0; i < w.length; i++) {
      if (longestAt(w, i) case final p?) return p;
    }
    return null;
  }

  _Phrase? exactly(List<String> w) {
    if (w.isEmpty) return null;
    for (final p in _byFirst[w.first] ?? const <_Phrase>[]) {
      if (p.exact && p.words.length == w.length && _same(p.words, w)) return p;
    }
    return null;
  }

  static bool _same(List<String> a, List<String> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class _Index {
  _Index() {
    for (var i = 0; i < kLocalStations.length; i++) {
      final s = kLocalStations[i];
      if (s.call.isNotEmpty) calls[s.call.toLowerCase()] = i;
      // Only explicit aliases: display names like "9News" or "Local 10"
      // are too generic across markets (and countries).
      for (final a in s.aliases) {
        if (a.startsWith('~')) {
          bags.add((localWords(a.substring(1)).toSet(), i));
          continue;
        }
        final exact = a.startsWith('=');
        aliases.add(_Phrase(localWords(exact ? a.substring(1) : a), i, exact: exact));
      }
      if (s.network.isNotEmpty) byMarketNet.putIfAbsent('${s.market}|${s.network}', () => i);
    }
    for (var c = 0; c < kLocalCities.length; c++) {
      for (final a in kLocalCities[c].aliases) {
        cities.add(_Phrase(localWords(a), c));
        // Short ones ("ny", "dc", "sf") are too loose to mention a city alone.
        if (a.length >= 5 || a == 'nyc') mentions.add(_Phrase(localWords(a), c));
      }
    }
  }

  final calls = <String, int>{};
  final aliases = _Phrases();

  /// '~' aliases: all the words, in any order ("New Jersey 12 News").
  final bags = <(Set<String>, int)>[];

  /// The bag alias with the most words that the name has all of.
  (Set<String>, int)? bagIn(Set<String> ws) {
    (Set<String>, int)? best;
    for (final b in bags) {
      if ((best == null || b.$1.length > best.$1.length) && ws.containsAll(b.$1)) best = b;
    }
    return best;
  }

  final cities = _Phrases();
  final mentions = _Phrases();
  final byMarketNet = <String, int>{};

  static const _callSuffixes = ['dt', 'tv', 'ld', 'cd', 'hd'];

  /// A call sign word ("wabc", "wabcdt") -> station.
  int? callOf(String w) {
    if (calls[w] case final i?) return i;
    if (w.length >= 5) {
      for (final suf in _callSuffixes) {
        if (w.endsWith(suf)) return calls[w.substring(0, w.length - 2)];
      }
    }
    return null;
  }
}

typedef LocalMatches = ({List<List<int>> stations, Map<String, List<int>> mentions});

/// Matches the playlist (by position) to [kLocalStations]: by call sign in
/// the name or tvg-id, by station name/alias ("News 12 New Jersey"), or by a
/// network plus city ("ABC 7 New York", or "ABC" in a "New York" group).
/// Each channel goes to at most one station. Channels that only mention a
/// city (name or group) are listed under [LocalMatches.mentions].
LocalMatches matchLocals(List<String> names, List<String> groups, List<String> tvgIds) {
  final idx = _Index();
  final stations = [for (final _ in kLocalStations) <int>[]];
  final mentions = <String, List<int>>{};
  for (var ch = 0; ch < names.length; ch++) {
    final name = names[ch];
    // Not live station feeds, or event channels ("Knicks vs Celtics").
    if (_skip.hasMatch(name) || _event.hasMatch(name)) continue;
    final w = localWords(name);
    if (w.isEmpty) continue;
    final ws = w.toSet();
    final groupWords = ch < groups.length ? localWords(groups[ch]) : const <String>[];
    // Where the name says it is: "Buffalo, NY" is Buffalo, not New York.
    final cityWords = switch (_cityState.firstMatch(name)) { final m? => localWords(m.group(1)!), null => w };

    bool allowed(int s) => !kLocalStations[s].not.any(ws.contains);
    bool hasContext(int s) {
      final st = kLocalStations[s];
      if (st.dial > 0 && ws.contains('${st.dial}')) return true;
      if (st.network.isNotEmpty && ws.contains(st.network.toLowerCase())) return true;
      final c = idx.cities.firstIn(cityWords);
      return c != null && kLocalCities[c.target].id == st.market;
    }

    int? found;
    // 1. Call sign in the name, then in the tvg-id.
    for (final word in [...w, if (ch < tvgIds.length) ...localWords(tvgIds[ch])]) {
      final s = idx.callOf(word);
      if (s != null && allowed(s) && (!kLocalStations[s].weakCall || hasContext(s))) {
        found = s;
        break;
      }
    }
    // 2. A station's name or alias.
    if (found == null) {
      final p = idx.aliases.exactly(_baseWords(name)) ?? idx.aliases.longestIn(w);
      final b = idx.bagIn(ws);
      // The more specific of the two ("News 12 New Jersey" beats "News 12").
      final t = b != null && (p == null || b.$1.length > p.words.length) ? b.$2 : p?.target;
      if (t != null && allowed(t)) found = t;
    }
    // 3. Network + city (from the name, else the group). Not when the name
    // has a call sign we don't know: that's another station ("CW 23 (WNLO)").
    if (found == null && !ws.any(_notStation.contains) && !_otherCall(name, idx)) {
      final net = w.map((x) => _networkWords[x]).whereType<String>().firstOrNull;
      if (net != null) {
        final c = idx.cities.firstIn(cityWords) ?? (identical(cityWords, w) ? idx.cities.firstIn(groupWords) : null);
        if (c != null) found = idx.byMarketNet['${kLocalCities[c.target].id}|$net'];
      }
    }
    if (found != null) {
      stations[found].add(ch);
      continue;
    }
    // Not a known station: does it mention a city?
    final m = idx.mentions.firstIn(cityWords) ?? idx.mentions.firstIn(groupWords);
    if (m != null) (mentions[kLocalCities[m.target].id] ??= []).add(ch);
  }
  return (stations: stations, mentions: mentions);
}

/// The name has a capitalised call sign that isn't one of ours.
bool _otherCall(String name, _Index idx) {
  for (final m in _callRe.allMatches(name)) {
    final c = m.group(1)!;
    if (!_callStop.contains(c) && !idx.calls.containsKey(c.toLowerCase())) return true;
  }
  return false;
}

/// [matchLocals] on a background isolate (top-level so the closure captures
/// only the lists).
Future<LocalMatches> matchLocalsInBackground(List<String> names, List<String> groups, List<String> tvgIds) =>
    Isolate.run(() => matchLocals(names, groups, tvgIds));
