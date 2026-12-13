import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'dart:convert';
import '../utils/colors.dart';
import '../utils/appointment_utils.dart';

// ── Free OpenStreetMap-based clinic search (no API key / no billing) ────────
// Overpass API   -> queries real-world clinic data tagged amenity=dentist
// Nominatim API  -> converts a typed city name into lat/lng for city search
const String _kOverpassUrl = 'https://overpass-api.de/api/interpreter';
const String _kNominatimUrl = 'https://nominatim.openstreetmap.org/search';
// Nominatim's usage policy requires a descriptive User-Agent identifying the app.
const Map<String, String> _kOsmHeaders = {
  'User-Agent': 'OralVisionApp/1.0 (FYP dental app; contact: moizpirzada1)',
};

class FindDentistScreen extends StatefulWidget {
  const FindDentistScreen({super.key});

  @override
  State<FindDentistScreen> createState() => _FindDentistScreenState();
}

class _FindDentistScreenState extends State<FindDentistScreen>
    with SingleTickerProviderStateMixin {
  final _supabase = Supabase.instance.client;
  final _searchController = TextEditingController();
  final _citySearchController = TextEditingController();
  String _searchQuery = '';
  String _selectedFilter = 'All';
  bool _isLoading = true;
  bool _isLoadingNearby = false;
  List<Map<String, dynamic>> _dentists = [];
  List<Map<String, dynamic>> _nearbyPlaces = [];
  String? _error;
  String? _nearbyError;
  late TabController _tabController;

  int _selectedRadius = 500; // meters
  bool _isCitySearch = false;
  String _cityLabel = '';

  final List<String> _filters = [
    'All',
    'General Dentist',
    'Orthodontist',
    'Periodontist',
    'Endodontist',
    'Oral Surgeon',
    'Pediatric Dentist',
    'Prosthodontist',
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadDentists();
    _loadNearbyDentists();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    _citySearchController.dispose();
    super.dispose();
  }

  Future<void> _loadDentists() async {
    setState(() => _isLoading = true);
    try {
      List<dynamic> dentistProfiles = [];
      try {
        final res = await _supabase.from('dentist_profiles').select(
            'user_id, clinic_name, specialization, city, experience_years, license_number');
        if (res != null) {
          dentistProfiles = List<dynamic>.from(res as List);
        }
      } catch (e) {
        debugPrint('Error loading dentist_profiles: $e');
      }

      final dentistIds = dentistProfiles
          .map((dp) => dp['user_id'] as String?)
          .whereType<String>()
          .toList();

      List<dynamic> profiles = [];
      if (dentistIds.isNotEmpty) {
        try {
          final res = await _supabase
              .from('profiles')
              .select('id, full_name, phone, role')
              .inFilter('id', dentistIds);
          if (res != null) {
            profiles = List<dynamic>.from(res as List);
          }
        } catch (_) {
          try {
            final res = await _supabase
                .from('profiles')
                .select('id, full_name, phone')
                .inFilter('id', dentistIds);
            if (res != null) {
              profiles = List<dynamic>.from(res as List);
            }
          } catch (e) {
            debugPrint('Error loading profiles: $e');
          }
        }
      }

      final bookedByDentist = <String, Set<String>>{};
      try {
        final today = DateTime.now().toIso8601String().substring(0, 10);
        final appointments = await _supabase
            .from('appointments')
            .select('dentist_id, appointment_time, status')
            .eq('appointment_date', today)
            .neq('status', 'cancelled');

        if (appointments != null) {
          for (final row in appointments as List) {
            final id = row['dentist_id'] as String?;
            final time = row['appointment_time'] as String?;
            if (id != null && time != null) {
              bookedByDentist.putIfAbsent(id, () => {});
              bookedByDentist[id]!.add(time);
            }
          }
        }
      } catch (e) {
        debugPrint('Error loading appointments: $e');
      }

      final profileMap = <String, Map<String, dynamic>>{};
      for (final p in profiles) {
        if (p is Map && p['id'] != null) {
          profileMap[p['id'] as String] = Map<String, dynamic>.from(p);
        }
      }

      final now = DateTime.now();
      final merged = dentistProfiles.map((extra) {
        if (extra is! Map) return null;
        final userId = extra['user_id'] as String?;
        if (userId == null) return null;
        final profile = profileMap[userId] ?? {};

        final availableSlots = AppointmentUtils.availableSlots(
          selectedDate: now,
          bookedSlots: bookedByDentist[userId] ?? {},
          now: now,
        );

        return {
          'id': userId,
          'full_name': profile['full_name'] ?? 'Dentist',
          'phone': profile['phone'] ?? '',
          'clinic_name': extra['clinic_name'] ?? 'Dental Clinic',
          'specialization': extra['specialization'] ?? 'General Dentist',
          'city': extra['city'] ?? 'Not specified',
          'experience_years': extra['experience_years'] ?? 0,
          'license_number': extra['license_number'] ?? '',
          'available': availableSlots.isNotEmpty,
          'available_slots_today': availableSlots.length,
          'rating': 4.5 + (userId.hashCode.abs() % 5) / 10,
          'about':
              'Experienced ${extra['specialization'] ?? 'dental specialist'} with ${extra['experience_years'] ?? 0}+ years serving patients at ${extra['clinic_name'] ?? 'our clinic'}.',
          'services': _servicesFor(extra['specialization'] ?? 'General Dentist'),
        };
      }).whereType<Map<String, dynamic>>().toList();

      setState(() {
        _dentists = List<Map<String, dynamic>>.from(merged);
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      setState(() {
        _isLoading = false;
        _error = 'Could not load dentists. Pull to refresh.';
      });
    }
  }

  // ── OSM helpers ────────────────────────────────────────────────────────

  /// Runs an Overpass query for dentist-tagged places around [lat],[lng]
  /// within [radiusM] metres. Returns raw Overpass "elements".
  Future<List<dynamic>> _overpassDentistQuery({
    required double lat,
    required double lng,
    required int radiusM,
  }) async {
    final query = '''
[out:json][timeout:25];
(
  node(around:$radiusM,$lat,$lng)["amenity"="dentist"];
  way(around:$radiusM,$lat,$lng)["amenity"="dentist"];
  node(around:$radiusM,$lat,$lng)["healthcare"="dentist"];
  way(around:$radiusM,$lat,$lng)["healthcare"="dentist"];
);
out center tags;
''';

    final response = await http
        .post(
          Uri.parse(_kOverpassUrl),
          headers: _kOsmHeaders,
          body: {'data': query},
        )
        .timeout(const Duration(seconds: 25));

    if (response.statusCode != 200) {
      throw Exception('Overpass HTTP ${response.statusCode}');
    }

    final data = json.decode(response.body);
    return data['elements'] as List? ?? [];
  }

  /// Converts one Overpass element (node or way) into the map shape the UI expects.
  Map<String, dynamic> _placeFromOsmElement(
    dynamic el, {
    double? userLat,
    double? userLng,
  }) {
    final tags = Map<String, dynamic>.from(el['tags'] ?? {});
    double? lat = (el['lat'] as num?)?.toDouble();
    double? lng = (el['lon'] as num?)?.toDouble();
    if (lat == null && el['center'] != null) {
      lat = (el['center']['lat'] as num?)?.toDouble();
      lng = (el['center']['lon'] as num?)?.toDouble();
    }

    final addrParts = [
      tags['addr:housenumber'],
      tags['addr:street'],
      tags['addr:suburb'],
      tags['addr:city'],
    ].where((p) => p != null && p.toString().trim().isNotEmpty).join(', ');

    double distance = 0;
    if (userLat != null && userLng != null && lat != null && lng != null) {
      distance = Geolocator.distanceBetween(userLat, userLng, lat, lng);
    }

    return {
      'place_id': '${el['type']}_${el['id']}',
      'name': tags['name'] ?? 'Dental Clinic',
      'address': addrParts.isNotEmpty
          ? addrParts
          : (tags['addr:full'] ?? 'Address not available'),
      'phone': tags['phone'] ?? tags['contact:phone'],
      'website': tags['website'] ?? tags['contact:website'],
      'opening_hours': tags['opening_hours'],
      'rating': 0.0, // OSM has no ratings
      'total_ratings': 0,
      'open_now': false, // unreliable to compute from raw opening_hours text
      'distance_m': distance.round(),
      'lat': lat,
      'lng': lng,
    };
  }

  Future<void> _loadNearbyDentists() async {
    setState(() {
      _isLoadingNearby = true;
      _nearbyError = null;
      _isCitySearch = false;
    });

    double lat = 31.5204;
    double lng = 74.3587;
    bool usingFallback = false;

    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        usingFallback = true;
      } else {
        try {
          final position = await Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.low,
            timeLimit: const Duration(seconds: 4),
          );
          lat = position.latitude;
          lng = position.longitude;
        } catch (_) {
          usingFallback = true;
        }
      }

      final elements = await _overpassDentistQuery(
        lat: lat,
        lng: lng,
        radiusM: usingFallback ? 5000 : _selectedRadius,
      );

      final places = elements
          .map((el) => _placeFromOsmElement(el, userLat: lat, userLng: lng))
          .toList();

      places.sort((a, b) =>
          (a['distance_m'] as int).compareTo(b['distance_m'] as int));

      setState(() {
        _nearbyPlaces = List<Map<String, dynamic>>.from(places);
        _isLoadingNearby = false;
        if (usingFallback) {
          _nearbyError = 'Showing fallback results for Lahore (GPS unavailable).';
          _isCitySearch = true;
          _cityLabel = 'Lahore';
        }
      });
    } catch (e) {
      setState(() {
        _isLoadingNearby = false;
        _nearbyError = 'Could not fetch clinic data from map server. Try searching by city name below.';
      });
    }
  }

  Future<void> _searchByCity(String city) async {
    if (city.trim().isEmpty) return;
    setState(() {
      _isLoadingNearby = true;
      _nearbyError = null;
      _isCitySearch = true;
      _cityLabel = city.trim();
    });

    try {
      // Step 1: geocode the city name to coordinates via Nominatim.
      final geoUrl = Uri.parse(
        '$_kNominatimUrl?q=${Uri.encodeComponent(city.trim())}'
        '&format=json&limit=1&countrycodes=pk',
      );
      final geoResponse =
          await http.get(geoUrl, headers: _kOsmHeaders).timeout(const Duration(seconds: 15));

      if (geoResponse.statusCode != 200) {
        setState(() {
          _isLoadingNearby = false;
          _nearbyError = 'Could not look up that city (HTTP ${geoResponse.statusCode}).';
        });
        return;
      }

      var geoResults = json.decode(geoResponse.body) as List;
      if (geoResults.isEmpty) {
        // Fallback: search globally if not found in Pakistan
        final globalUrl = Uri.parse(
          '$_kNominatimUrl?q=${Uri.encodeComponent(city.trim())}'
          '&format=json&limit=1',
        );
        final globalResponse =
            await http.get(globalUrl, headers: _kOsmHeaders).timeout(const Duration(seconds: 15));
        if (globalResponse.statusCode == 200) {
          geoResults = json.decode(globalResponse.body) as List;
        }
      }

      if (geoResults.isEmpty) {
        setState(() {
          _isLoadingNearby = false;
          _nearbyError = 'Could not find "$city". Try a different spelling.';
        });
        return;
      }

      final cityLat = double.parse(geoResults[0]['lat']);
      final cityLng = double.parse(geoResults[0]['lon']);

      // Step 2: search a wide radius around the city center for dentists.
      final elements = await _overpassDentistQuery(
        lat: cityLat,
        lng: cityLng,
        radiusM: 15000,
      );

      final places = elements
          .map((el) => _placeFromOsmElement(el, userLat: cityLat, userLng: cityLng))
          .toList();

      places.sort((a, b) =>
          (a['distance_m'] as int).compareTo(b['distance_m'] as int));

      setState(() {
        _nearbyPlaces = List<Map<String, dynamic>>.from(places);
        _isLoadingNearby = false;
      });
    } catch (e) {
      setState(() {
        _isLoadingNearby = false;
        _nearbyError = e.toString().contains('TimeoutException') ||
                e.toString().contains('timeout')
            ? 'The map server is slow to respond right now. Try again in a moment.'
            : 'Search failed. Check your internet connection.';
      });
    }
  }

  void _resetToNearby() {
    _citySearchController.clear();
    _loadNearbyDentists();
  }

  void _openPlaceDetails(Map<String, dynamic> place) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlaceDetailSheet(place: place),
    );
  }

  List<String> _servicesFor(String spec) {
    switch (spec) {
      case 'Orthodontist':
        return ['Braces', 'Aligners', 'Bite Correction'];
      case 'Periodontist':
        return ['Gum Treatment', 'Deep Cleaning', 'Graft Surgery'];
      case 'Endodontist':
        return ['Root Canal', 'Pulp Therapy', 'Apicoectomy'];
      case 'Oral Surgeon':
        return ['Extractions', 'Implants', 'Jaw Surgery'];
      case 'Pediatric Dentist':
        return ['Child Check-ups', 'Fluoride Treatment', 'Sealants'];
      case 'Prosthodontist':
        return ['Crowns', 'Dentures', 'Bridges'];
      default:
        return ['Check-ups', 'Fillings', 'Cleaning', 'X-rays'];
    }
  }

  List<Map<String, dynamic>> get _filteredDentists {
    return _dentists.where((d) {
      final spec = d['specialization'] as String;
      final matchesFilter = _selectedFilter == 'All' || spec == _selectedFilter;
      final q = _searchQuery.toLowerCase();
      final matchesSearch = q.isEmpty ||
          (d['full_name'] as String).toLowerCase().contains(q) ||
          spec.toLowerCase().contains(q) ||
          (d['city'] as String).toLowerCase().contains(q) ||
          (d['clinic_name'] as String).toLowerCase().contains(q);
      return matchesFilter && matchesSearch;
    }).toList();
  }

  void _openDetail(Map<String, dynamic> dentist) {
    Navigator.pushNamed(context, '/dentist-detail', arguments: dentist);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F7FB),
      appBar: AppBar(
        backgroundColor: AppColors.patient,
        elevation: 0,
        title: const Text(
          'Find Dental Specialists',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const [
            Tab(text: 'Registered Doctors'),
            Tab(text: 'Nearby / City'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          // ── Tab 1: Registered dentists ──
          Column(
            children: [
              Container(
                color: AppColors.patient,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    decoration: const InputDecoration(
                      hintText: 'Search by name, specialty or city...',
                      prefixIcon: Icon(Icons.search, color: AppColors.patient),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ),
              Container(
                color: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: _filters.map((filter) {
                      final isSelected = _selectedFilter == filter;
                      return GestureDetector(
                        onTap: () => setState(() => _selectedFilter = filter),
                        child: Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.patient
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            filter,
                            style: TextStyle(
                              color: isSelected
                                  ? Colors.white
                                  : AppColors.textLight,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Text(
                      '${_filteredDentists.length} specialists found',
                      style: const TextStyle(
                          color: AppColors.textLight, fontSize: 13),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: _loadDentists,
                      icon:
                          const Icon(Icons.refresh, color: AppColors.patient),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _filteredDentists.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.search_off,
                                    size: 60, color: AppColors.textLight),
                                const SizedBox(height: 12),
                                Text(
                                  _error ?? 'No specialists found',
                                  style: const TextStyle(
                                      color: AppColors.textLight),
                                  textAlign: TextAlign.center,
                                ),
                                if (_error != null) ...[
                                  const SizedBox(height: 12),
                                  ElevatedButton(
                                    onPressed: _loadDentists,
                                    style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.patient),
                                    child: const Text('Retry',
                                        style: TextStyle(color: Colors.white)),
                                  ),
                                ],
                              ],
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _filteredDentists.length,
                            itemBuilder: (context, index) {
                              final d = _filteredDentists[index];
                              return _DentistCard(
                                dentist: d,
                                onTap: () => _openDetail(d),
                              );
                            },
                          ),
              ),
            ],
          ),

          // ── Tab 2: Nearby + city-wide search via OpenStreetMap ──
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [500, 2000, 5000, 20000].map((r) {
                          final isSelected = !_isCitySearch && _selectedRadius == r;
                          final label = r < 1000 ? '${r}m' : '${r ~/ 1000}km';
                          return GestureDetector(
                            onTap: () {
                              setState(() => _selectedRadius = r);
                              _loadNearbyDentists();
                            },
                            child: Container(
                              margin: const EdgeInsets.only(right: 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? AppColors.patient
                                    : Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                label,
                                style: TextStyle(
                                  color: isSelected
                                      ? Colors.white
                                      : AppColors.textLight,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: TextField(
                              controller: _citySearchController,
                              decoration: const InputDecoration(
                                hintText: 'Search a city, e.g. Lahore',
                                prefixIcon: Icon(Icons.location_city, size: 20),
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(vertical: 12),
                              ),
                              onSubmitted: _searchByCity,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () => _searchByCity(_citySearchController.text),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.patient,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Icon(Icons.search, color: Colors.white),
                        ),
                      ],
                    ),
                    if (_isCitySearch) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Chip(
                          label: Text('Results for "$_cityLabel"'),
                          onDeleted: _resetToNearby,
                          deleteIcon: const Icon(Icons.close, size: 16),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: _isLoadingNearby
                    ? const Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 16),
                            Text('Finding dental clinics...',
                                style: TextStyle(color: AppColors.textLight)),
                          ],
                        ),
                      )
                    : _nearbyError != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(Icons.location_off,
                                      size: 60, color: AppColors.textLight),
                                  const SizedBox(height: 12),
                                  Text(
                                    _nearbyError!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        color: AppColors.textLight),
                                  ),
                                  const SizedBox(height: 16),
                                  ElevatedButton.icon(
                                    onPressed: _isCitySearch
                                        ? () => _searchByCity(_cityLabel)
                                        : _loadNearbyDentists,
                                    icon: const Icon(Icons.refresh),
                                    label: const Text('Try Again'),
                                    style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.patient,
                                        foregroundColor: Colors.white),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _nearbyPlaces.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.search_off,
                                        size: 60, color: AppColors.textLight),
                                    const SizedBox(height: 12),
                                    const Text('No dental clinics found nearby',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            color: AppColors.textLight)),
                                    const SizedBox(height: 4),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 24),
                                      child: Text(
                                        _isCitySearch
                                            ? 'Try a larger nearby city or check the spelling.'
                                            : 'Try increasing the search radius above.',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                            color: AppColors.textLight, fontSize: 12),
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    ElevatedButton.icon(
                                      onPressed: _isCitySearch
                                          ? () => _searchByCity(_cityLabel)
                                          : _loadNearbyDentists,
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('Refresh'),
                                      style: ElevatedButton.styleFrom(
                                          backgroundColor: AppColors.patient,
                                          foregroundColor: Colors.white),
                                    ),
                                  ],
                                ),
                              )
                            : RefreshIndicator(
                                onRefresh: _isCitySearch
                                    ? () => _searchByCity(_cityLabel)
                                    : _loadNearbyDentists,
                                child: ListView(
                                  padding: const EdgeInsets.all(16),
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      margin: const EdgeInsets.only(bottom: 16),
                                      decoration: BoxDecoration(
                                        color: AppColors.patient
                                            .withValues(alpha: 0.08),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                            color: AppColors.patient
                                                .withValues(alpha: 0.2)),
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(Icons.location_on,
                                              color: AppColors.patient,
                                              size: 20),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              '${_nearbyPlaces.length} dental clinics found (OpenStreetMap). Tap a clinic for details.',
                                              style: const TextStyle(
                                                color: AppColors.patient,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    ..._nearbyPlaces.map((place) =>
                                        _NearbyPlaceCard(
                                          place: place,
                                          onTap: () => _openPlaceDetails(place),
                                        )),
                                  ],
                                ),
                              ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Registered dentist card (unchanged) ──────────────────────────────────────

class _DentistCard extends StatelessWidget {
  final Map<String, dynamic> dentist;
  final VoidCallback onTap;

  const _DentistCard({required this.dentist, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isAvailable = dentist['available'] as bool;
    final slots = dentist['available_slots_today'] as int;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AppColors.patient.withValues(alpha: 0.15),
                          AppColors.accent.withValues(alpha: 0.15),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Center(
                      child: Text(
                        (dentist['full_name'] as String)[0].toUpperCase(),
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: AppColors.patient,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Dr. ${dentist['full_name']}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                  color: AppColors.textDark,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: isAvailable
                                    ? AppColors.patient.withValues(alpha: 0.12)
                                    : AppColors.error.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                isAvailable ? 'Available' : 'Fully Booked',
                                style: TextStyle(
                                  color: isAvailable
                                      ? AppColors.patient
                                      : AppColors.error,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(dentist['specialization'],
                            style: const TextStyle(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text(dentist['clinic_name'],
                            style: const TextStyle(
                                color: AppColors.textLight, fontSize: 12)),
                        Text(dentist['city'],
                            style: const TextStyle(
                                color: AppColors.textLight, fontSize: 12)),
                        if (isAvailable) ...[
                          const SizedBox(height: 6),
                          Text(
                            '$slots slot${slots == 1 ? '' : 's'} available today',
                            style: const TextStyle(
                                color: AppColors.patient,
                                fontSize: 12,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onTap,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.patient,
                        side: const BorderSide(color: AppColors.patient),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('View Profile'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: isAvailable
                          ? () {
                              Navigator.pushNamed(context, '/book-appointment',
                                  arguments: {'dentistId': dentist['id']});
                            }
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.patient,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Book Now',
                          style: TextStyle(color: Colors.white)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Nearby place card (OpenStreetMap result) ──────────────────────────────

class _NearbyPlaceCard extends StatelessWidget {
  final Map<String, dynamic> place;
  final VoidCallback onTap;

  const _NearbyPlaceCard({required this.place, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final distanceM = place['distance_m'] as int;
    final distanceText = distanceM < 1000
        ? '${distanceM}m away'
        : '${(distanceM / 1000).toStringAsFixed(1)}km away';
    final hasPhone = place['phone'] != null;
    final hasHours = place['opening_hours'] != null;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: AppColors.patient.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.local_hospital,
                        color: AppColors.patient, size: 26),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          place['name'],
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: AppColors.textDark,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            const Icon(Icons.location_on,
                                size: 13, color: AppColors.textLight),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(
                                place['address'],
                                style: const TextStyle(
                                    color: AppColors.textLight, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            if (distanceM > 0) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: AppColors.patient.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.directions_walk,
                                        size: 12, color: AppColors.patient),
                                    const SizedBox(width: 3),
                                    Text(
                                      distanceText,
                                      style: const TextStyle(
                                        color: AppColors.patient,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            if (hasPhone) ...[
                              const Icon(Icons.phone,
                                  size: 12, color: AppColors.textLight),
                              const SizedBox(width: 3),
                              const Text('Phone listed',
                                  style: TextStyle(
                                      fontSize: 11, color: AppColors.textLight)),
                            ] else if (hasHours) ...[
                              const Icon(Icons.access_time,
                                  size: 12, color: AppColors.textLight),
                              const SizedBox(width: 3),
                              const Text('Hours listed',
                                  style: TextStyle(
                                      fontSize: 11, color: AppColors.textLight)),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right, color: AppColors.textLight),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F4FF),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline,
                        size: 14, color: AppColors.patient),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Tap to view details & directions',
                        style: TextStyle(
                          color: AppColors.patient,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Clinic detail bottom sheet ────────────────────────────────────────────
// No second API call needed — Overpass already returned everything
// (name, address, phone, website, opening hours) in the search results.

class _PlaceDetailSheet extends StatelessWidget {
  final Map<String, dynamic> place;

  const _PlaceDetailSheet({required this.place});

  Future<void> _call(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _getDirections() async {
    final lat = place['lat'] as double?;
    final lng = place['lng'] as double?;
    if (lat == null || lng == null) return;
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng',
    );
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _openWebsite(String url) async {
    final fixedUrl = url.startsWith('http') ? url : 'https://$url';
    final uri = Uri.parse(fixedUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = place['name'] as String;
    final address = place['address'] as String;
    final phone = place['phone'] as String?;
    final website = place['website'] as String?;
    final openingHours = place['opening_hours'] as String?;
    final hasCoords = place['lat'] != null && place['lng'] != null;

    return DraggableScrollableSheet(
      initialChildSize: 0.5,
      minChildSize: 0.3,
      maxChildSize: 0.85,
      builder: (context, scrollController) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                name,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.bold, color: AppColors.textDark),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.patient.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  'Sourced from OpenStreetMap',
                  style: TextStyle(
                    color: AppColors.patient,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.location_on, size: 18, color: AppColors.patient),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(address,
                        style: const TextStyle(color: AppColors.textDark, fontSize: 14)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (phone != null) ...[
                Row(
                  children: [
                    const Icon(Icons.phone, size: 18, color: AppColors.patient),
                    const SizedBox(width: 8),
                    Text(phone,
                        style: const TextStyle(color: AppColors.textDark, fontSize: 14)),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (openingHours != null) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.access_time, size: 18, color: AppColors.patient),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(openingHours,
                          style: const TextStyle(color: AppColors.textDark, fontSize: 14)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (phone == null && openingHours == null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'No phone or hours listed for this clinic in OpenStreetMap data. Directions are still available below.',
                    style: TextStyle(color: AppColors.textLight, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  if (phone != null)
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () => _call(phone),
                        icon: const Icon(Icons.call, size: 18),
                        label: const Text('Call'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.patient,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                  if (phone != null) const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: hasCoords ? _getDirections : null,
                      icon: const Icon(Icons.directions, size: 18),
                      label: const Text('Directions'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.patient,
                        side: const BorderSide(color: AppColors.patient),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                ],
              ),
              if (website != null) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => _openWebsite(website),
                  icon: const Icon(Icons.language, size: 18),
                  label: const Text('Visit Website'),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}