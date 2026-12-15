/**
 * JChat 3.0 — Map Screen (Tasks 4.1 + 4.6 integration)
 *
 *   - Native platform maps via JChatMap (Apple Maps on iOS, native Android)
 *   - Location permission via expo-location; city-center fallback
 *   - Style switcher: Normal / Satellite / Terrain
 *   - BusinessPin teardrops (Task 4.2)
 *   - FilterPanel: chips + advanced filters + search (Task 4.6)
 *   - Tap a pin → BusinessPreviewCard bottom sheet (Task 2.3)
 *
 * DEFERRED: HeatmapLayer (Google-Maps-only) — see HeatmapLayer.tsx comment.
 * TODO(Task 4.5): mount <MapReactionOverlay> — needs coordinate→point resolver.
 */

import React, { useState, useEffect, useRef, useCallback, useMemo } from 'react';
import {
  View,
  Text,
  StyleSheet,
  TouchableOpacity,
  Platform,
  AppState,
  Keyboard,
  Pressable,
  StatusBar,
  useColorScheme,
} from 'react-native';
import { Spinner } from '../../components/common/Spinner';
import { AppModal } from '../../components/common/AppModal';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import * as Location from 'expo-location';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { Linking } from 'react-native';
import { useTranslation } from 'react-i18next';
import { IconMap, IconMapPin, IconSatellite, IconPlus, IconMinus, IconCurrentLocation } from '@tabler/icons-react-native';
import type MapView from 'react-native-maps';
import type { Region } from 'react-native-maps';
import { useIsFocused, useNavigation } from '@react-navigation/native';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';

import JChatMap, { type MapStyleVariant } from '../../components/map/JChatMap';
import BusinessPin from '../../components/map/BusinessPin';
import FilterPanel, { defaultFilters, type MapFilters } from '../../components/map/FilterPanel';
import MapSearchResults from '../../components/map/MapSearchResults';
import { searchBusinesses, SEARCH_DEBOUNCE_MS } from '../../utils/mapSearch';
import BusinessPreviewCard from '../../components/map/BusinessPreviewCard';
import { getOpenStatus, isOpenNow, type HoursMap } from '../../utils/hours';
import { haversineMeters } from '../../services/geofence';
import { useReviewBypassIds, useReviewBypassRecheck } from '../../hooks/useReviewBypassIds';
import { insideRadiusForCard } from '../../utils/reviewMode';
import { distanceText } from '../../utils/distanceText';
import { resolvePinModes, type CollisionPin } from '../../utils/pinCollision';
import { fetchPeopleCounts } from '../../services/venuePresence';
import { PIN_SHOWS_LOGO } from '../../components/map/pinLogoSupport';
import ReservationScreen from '../reservations/ReservationScreen';
import { buildCategoryOptions, categoryMatches } from '../../utils/categories';
import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { useThemeColors } from '../../theme/colors';
import { palette } from '../../theme/tokens';
import { typeCap, typeStyle } from '../../theme/typography';
import type { MainStackParamList } from '../../navigation/AppNavigator';
import { useHomeBarInset } from '../../components/venue/HomeBarInset';
import { shareContent } from '../../utils/shareContent';
import { BUSINESS_CARD_COLUMNS, resolveMainRoomId, toCardBusiness } from '../../services/businesses';
import { newEntryNonce } from '../../utils/entrySheet';

type MapNav = NativeStackNavigationProp<MainStackParamList>;

interface MapBusiness {
  id: string;
  name: string;
  category: string;
  icon_emoji: string;
  icon_url?: string | null;
  /** businesses.logo_url: the logo drawn in the map pin. */
  logo_url?: string | null;
  lat: number;
  lng: number;
  status: string;
  activeCount: number;
  address: string;
  cover_url: string | null;
  hours: HoursMap | null;
  /** businesses.timezone (IANA): the hours are read in the venue's zone. null/missing = America/New_York. */
  timezone?: string | null;
  rating?: number;
  review_count?: number;
  slug?: string | null;
  /** businesses.description: the card shows it under the buttons. */
  description?: string | null;
  /** businesses.geofence_radius_m (meters): inside it the user can enter the chat. */
  geofence_radius_m?: number | null;
}

const FALLBACK_REGION: Region = {
  latitude: 25.7617,
  longitude: -80.1918,
  latitudeDelta: 0.05,
  longitudeDelta: 0.05,
};
const DEFAULT_DELTA = { latitudeDelta: 0.02, longitudeDelta: 0.02 };

// GPS timeout — if no fix in 8s, fall back to FALLBACK_REGION (common in emulators).
const LOCATION_TIMEOUT_MS = 8_000;

/** How often the people counts of the visible venues are refreshed while the map is open (foreground only). */
const PEOPLE_REFRESH_MS = 60_000;

/** Device position known to the screen. 'unavailable' = permission granted but no fix in time. */
type LocationState = 'checking' | 'granted' | 'denied' | 'unavailable';

/** Resolves/rejects like the promise, but always clears its own timer. */
async function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('location_timeout')), ms);
  });
  try {
    return await Promise.race([promise, timeout]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

/** Sends the user to the app's page in the system Settings (the only way back after a denial). */
function openAppSettings(): void {
  Linking.openSettings().catch(() => undefined);
}

/** The explanation before the system location prompt is shown once (B10-6). */
const PRE_PERMISSION_SEEN_KEY = 'map.prePermissionSeen';

const DEMO_BUSINESSES: MapBusiness[] = [
  { id: 'b1', name: 'The Rooftop Bar', category: 'Bar', icon_emoji: '🍸', lat: 25.765, lng: -80.193, status: 'verified', activeCount: 62, address: '100 Ocean Dr', cover_url: null, hours: null, rating: 4.6 },
  { id: 'b2', name: 'Bean Scene', category: 'Cafe', icon_emoji: '☕️', lat: 25.758, lng: -80.196, status: 'verified', activeCount: 14, address: '22 Collins Ave', cover_url: null, hours: null, rating: 4.3 },
  { id: 'b3', name: 'Taco Loco', category: 'Restaurant', icon_emoji: '🌮', lat: 25.7705, lng: -80.188, status: 'pending', activeCount: 3, address: '7 Washington Ave', cover_url: null, hours: null, rating: 4.1 },
  { id: 'b4', name: 'Pulse Live', category: 'Event', icon_emoji: '🎉', lat: 25.7555, lng: -80.184, status: 'verified', activeCount: 28, address: '500 Biscayne Blvd', cover_url: null, hours: null, rating: 4.8 },
];

interface StyleOption {
  variant: MapStyleVariant;
  Icon: React.ComponentType<{ size: number; color: string; strokeWidth: number }>;
}
const STYLE_OPTIONS: StyleOption[] = [
  { variant: 'normal', Icon: IconMap },
  { variant: 'satellite', Icon: IconSatellite },
];

export default function MapScreen() {
  const { t } = useTranslation('map');
  const c = useThemeColors();
  // Display-only labels for the style switcher — MapStyleVariant itself
  // (the persisted state) never changes.
  const styleLabels: Record<MapStyleVariant, string> = {
    normal: t('mapScreen.styleNormal'),
    satellite: t('mapScreen.styleSatellite'),
  };
  const insets = useSafeAreaInsets();
  // Android draws edge-to-edge: the map (light in both themes) runs under the status bar. A band of the theme's own surface sits under
  // the bar so the clock and battery read on any map or satellite tile, and the icons follow the THEME (not the tile under them).
  const mapScheme = useColorScheme();
  const mapFocused = useIsFocused();
  const statusBarTop = Math.max(insets.top, Platform.OS === 'android' ? StatusBar.currentHeight ?? 0 : 0);
  const homeBarInset = useHomeBarInset();
  const navigation = useNavigation<MapNav>();
  const mapRef = useRef<MapView>(null);
  const isMounted = useRef(true);

  useEffect(() => {
    isMounted.current = true;
    return () => { isMounted.current = false; };
  }, []);

  const [mapVariant, setMapVariant] = useState<MapStyleVariant>('normal');
  /** The Normal / Satellite picker is folded to one button by default (H-050): it opens on tap, closes on choosing or tapping outside. */
  const [styleOpen, setStyleOpen] = useState(false);

  const [region, setRegion] = useState<Region | null>(null);
  const [locationState, setLocationState] = useState<LocationState>('checking');
  const [userCoords, setUserCoords] = useState<{ lat: number; lng: number } | null>(null);

  const [businesses, setBusinesses] = useState<MapBusiness[]>([]);
  /** People in each venue now (venue_people_counts): only numbers, never who. A venue that is not here has 0. */
  const [peopleCounts, setPeopleCounts] = useState<Record<string, number>>({});
  const [businessesError, setBusinessesError] = useState(false);
  const [filters, setFilters] = useState<MapFilters>(defaultFilters);
  const [selected, setSelected] = useState<MapBusiness | null>(null);
  /** Size of the map view and the region it shows when it last stopped moving: pills that would cover each other become dots. */
  const [viewSize, setViewSize] = useState({ width: 0, height: 0 });
  const [viewRegion, setViewRegion] = useState<Region | null>(null);
  /** The business a table is being reserved at (the reservation form is open); null = closed. */
  const [reserveFor, setReserveFor] = useState<string | null>(null);

  /**
   * Reads the device position. The permission prompt is shown only when the user was never
   * asked (`allowPrompt`); a denial is never asked again — the banner sends them to Settings.
   */
  const readPosition = useCallback(async (allowPrompt: boolean): Promise<{ lat: number; lng: number } | null> => {
    try {
      let permission = await Location.getForegroundPermissionsAsync();
      if (permission.status === Location.PermissionStatus.UNDETERMINED && allowPrompt) {
        permission = await Location.requestForegroundPermissionsAsync();
      }
      if (!isMounted.current) return null;
      if (permission.status !== Location.PermissionStatus.GRANTED) {
        setLocationState('denied');
        setUserCoords(null);
        return null;
      }
      const pos = await withTimeout(
        Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced }),
        LOCATION_TIMEOUT_MS,
      );
      if (!isMounted.current) return null;
      const coords = { lat: pos.coords.latitude, lng: pos.coords.longitude };
      setUserCoords(coords);
      setLocationState('granted');
      return coords;
    } catch {
      if (isMounted.current) setLocationState('unavailable');
      return null;
    }
  }, []);

  const centerOn = useCallback((coords: { lat: number; lng: number }) => {
    const target = { latitude: coords.lat, longitude: coords.lng, ...DEFAULT_DELTA };
    setRegion(target);
    mapRef.current?.animateToRegion(target, 350);
  }, []);

  // First load: ask once if never asked (after a one-time explanation), then place the initial camera. The map is
  // only mounted after this, and it is never unmounted again (retries/recenter keep the camera).
  const [prePermission, setPrePermission] = useState(false);
  const startLocation = useCallback(async () => {
    const coords = await readPosition(true);
    if (!isMounted.current) return;
    setRegion(
      coords
        ? { latitude: coords.lat, longitude: coords.lng, ...DEFAULT_DELTA }
        : FALLBACK_REGION,
    );
  }, [readPosition]);
  useEffect(() => {
    void (async () => {
      try {
        const [permission, seen] = await Promise.all([
          Location.getForegroundPermissionsAsync(),
          AsyncStorage.getItem(PRE_PERMISSION_SEEN_KEY).catch(() => 'true'),
        ]);
        if (permission.status === Location.PermissionStatus.UNDETERMINED && seen !== 'true') {
          if (isMounted.current) setPrePermission(true);
          return;
        }
      } catch { /* fall through to the normal flow */ }
      await startLocation();
    })();
  }, [startLocation]);
  const continuePrePermission = useCallback(() => {
    setPrePermission(false);
    void AsyncStorage.setItem(PRE_PERMISSION_SEEN_KEY, 'true').catch(() => undefined);
    void startLocation();
  }, [startLocation]);

  // Back from Settings (permission just granted?): re-read silently, never prompting.
  useEffect(() => {
    const subscription = AppState.addEventListener('change', (state) => {
      if (state !== 'active' || locationState === 'granted' || locationState === 'checking') return;
      void readPosition(false).then((coords) => { if (coords) centerOn(coords); });
    });
    return () => subscription.remove();
  }, [locationState, readPosition, centerOn]);

  // Verified businesses. A failure keeps what is already on the map and shows a retry banner.
  const loadBusinesses = useCallback(async () => {
    if (!isSupabaseConfigured) { setBusinesses(DEMO_BUSINESSES); return; }
    setBusinessesError(false);
    try {
      const { data, error } = await supabase
        .from('businesses')
        .select(BUSINESS_CARD_COLUMNS)
        .eq('status', 'verified');
      if (error) throw error;
      if (!isMounted.current) return;
      const rows = (data ?? []) as unknown as Array<Parameters<typeof toCardBusiness>[0]>;
      setBusinesses(
        rows.flatMap((row) => {
          const business = toCardBusiness(row);
          // the live count comes from venue_people_counts (peopleCounts)
          return business ? [{ ...business, activeCount: 0 }] : [];
        }),
      );
    } catch (error) {
      console.warn('[map] businesses load error:', error);
      if (isMounted.current) setBusinessesError(true);
    }
  }, []);

  useEffect(() => { void loadBusinesses(); }, [loadBusinesses]);

  // People per venue: asked once the venues are loaded and again every minute while the map is open. If the database
  // function does not exist yet (or the call fails) fetchPeopleCounts answers null: the counts stay 0, the failure is
  // logged once, and the map stops asking.
  useEffect(() => {
    if (businesses.length === 0) return undefined;
    let cancelled = false;
    let timer: ReturnType<typeof setInterval> | null = null;
    const ids = businesses.map((b) => b.id);
    const refresh = async () => {
      const counts = await fetchPeopleCounts(ids);
      if (cancelled) return;
      if (counts === null) {
        if (timer) { clearInterval(timer); timer = null; }
        return;
      }
      setPeopleCounts(counts);
    };
    void refresh();
    timer = setInterval(() => { if (AppState.currentState === 'active') void refresh(); }, PEOPLE_REFRESH_MS);
    return () => {
      cancelled = true;
      if (timer) clearInterval(timer);
    };
  }, [businesses]);

  // The venues with their live count (the demo venues keep the number they carry).
  const businessesNow = useMemo(
    () => businesses.map((b) => ({ ...b, activeCount: peopleCounts[b.id] ?? b.activeCount })),
    [businesses, peopleCounts],
  );

  // Chips come from the categories that really exist on the loaded businesses.
  const categoryOptions = useMemo(() => buildCategoryOptions(businesses.map((b) => b.category)), [businesses]);

  const filtered = useMemo(
    () =>
      businessesNow.filter((b) => {
        if (!categoryMatches(b.category, filters.category)) return false;
        if (filters.openNow && !isOpenNow(b.hours, new Date(), b.timezone)) return false;
        // Radius: real distance from the user; without a position it is not applied.
        if (userCoords && filters.distanceKm !== 'all') {
          const meters = haversineMeters(userCoords.lat, userCoords.lng, b.lat, b.lng);
          if (meters > filters.distanceKm * 1000) return false;
        }
        if (filters.minActiveUsers > 0 && b.activeCount < filters.minActiveUsers) return false;
        if (filters.minRating > 0 && (b.rating ?? 0) < filters.minRating) return false;
        return true;
      }),
    [businessesNow, filters, userCoords],
  );

  // ── Search ───────────────────────────────────────────────────────────────────────
  // The typed text (kept by the FilterPanel in filters.searchQuery) does NOT filter the pins: after 150 ms it becomes a list under the search bar,
  // over the businesses already loaded (name or category, utils/mapSearch.ts). `searchOpen` closes the list (tap outside, a chosen row, Cancelar)
  // without touching the text; typing or focusing the field opens it again.
  const [debouncedQuery, setDebouncedQuery] = useState('');
  const [searchOpen, setSearchOpen] = useState(false);
  useEffect(() => {
    if (filters.searchQuery.trim() === '') {
      setDebouncedQuery('');
      setSearchOpen(false);
      return undefined;
    }
    setSearchOpen(true);
    const timer = setTimeout(() => setDebouncedQuery(filters.searchQuery), SEARCH_DEBOUNCE_MS);
    return () => clearTimeout(timer);
  }, [filters.searchQuery]);
  const searchResults = useMemo(() => searchBusinesses(businessesNow, debouncedQuery), [businessesNow, debouncedQuery]);
  const showSearchList = searchOpen && debouncedQuery.trim() !== '' && filters.searchQuery.trim() !== '';

  // Pill or dot for each pin (utils/pinCollision.ts). Recomputed when the map stops moving (onRegionChangeComplete),
  // when the venues or the user's position change, never on every frame.
  const pinModes = useMemo(() => {
    const shown = viewRegion ?? region;
    if (!shown) return {};
    const pins: CollisionPin[] = filtered.map((b) => ({
      id: b.id,
      name: b.name,
      lat: b.lat,
      lng: b.lng,
      count: b.activeCount,
      closed: getOpenStatus(b.hours, new Date(), b.timezone) === 'closed',
      logo: PIN_SHOWS_LOGO && !!(b.logo_url || b.icon_url),
    }));
    return resolvePinModes(pins, { region: shown, width: viewSize.width, height: viewSize.height }, userCoords);
  }, [filtered, viewRegion, region, viewSize, userCoords]);

  // The tapped business, with the real distance from the user. inside_radius: inside the venue's radius or not;
  // null (unknown) when there is no position or the venue has no radius — the card then does not warn and the
  // server decides on entry.
  const reviewBypassIds = useReviewBypassIds(); // review group: the server skips the distance, so the card must not block
  const selectedGeo = useMemo(() => {
    if (!selected || !userCoords) return { distance_m: undefined, distance: undefined, inside_radius: null as boolean | null };
    const distance_m = haversineMeters(userCoords.lat, userCoords.lng, selected.lat, selected.lng);
    const radius = selected.geofence_radius_m;
    return {
      distance_m,
      distance: distanceText(distance_m),
      inside_radius: insideRadiusForCard(typeof radius === 'number' && radius > 0 ? distance_m <= radius : null, selected.id, reviewBypassIds),
    };
  }, [selected, userCoords, reviewBypassIds]);
  // Safety net: a card that would block by distance asks the server once more before leaving the block (the server still decides on entry).
  useReviewBypassRecheck(selected?.id, selectedGeo.inside_radius === false);

  const searchDistanceLabel = useCallback(
    (business: MapBusiness): string | undefined => {
      if (!userCoords) return undefined;
      return distanceText(haversineMeters(userCoords.lat, userCoords.lng, business.lat, business.lng));
    },
    [userCoords],
  );

  /** A row of the search list: close the keyboard and the list, centre the map on the business and open its card (the same as tapping its pin). */
  const selectSearchResult = useCallback((business: MapBusiness) => {
    Keyboard.dismiss();
    setSearchOpen(false);
    const target = { latitude: business.lat, longitude: business.lng, ...DEFAULT_DELTA };
    setRegion(target);
    mapRef.current?.animateToRegion(target, 350);
    setSelected(business);
  }, []);

  // Recenter: a denied permission is never re-requested (the system would ignore it) — go to Settings.
  const recenterToUser = useCallback(async () => {
    const permission = await Location.getForegroundPermissionsAsync();
    if (permission.status === Location.PermissionStatus.DENIED) {
      setLocationState('denied');
      openAppSettings();
      return;
    }
    const coords = await readPosition(true);
    if (coords && isMounted.current) centerOn(coords);
  }, [readPosition, centerOn]);

  const handleZoom = useCallback(async (delta: number) => {
    const cam = await mapRef.current?.getCamera();
    if (!cam) return;
    if (Platform.OS === 'ios') {
      // Apple Maps uses altitude: lower = zoomed in, higher = zoomed out.
      // Each step halves (zoom in) or doubles (zoom out) the altitude.
      const currentAlt = cam.altitude ?? 10_000;
      const factor = delta > 0 ? 0.5 : 2;
      const nextAlt = Math.max(100, Math.min(10_000_000, currentAlt * factor));
      mapRef.current?.animateCamera({ ...cam, altitude: nextAlt }, { duration: 250 });
    } else {
      const nextZoom = Math.max(1, Math.min(20, (cam.zoom ?? 14) + delta));
      mapRef.current?.animateCamera({ ...cam, zoom: nextZoom }, { duration: 250 });
    }
  }, []);

  const handleNavigate = useCallback((lat: number, lng: number) => {
    const url = Platform.select({
      ios: `http://maps.apple.com/?daddr=${lat},${lng}`,
      android: `geo:0,0?q=${lat},${lng}`,
      default: `https://www.google.com/maps/dir/?api=1&destination=${lat},${lng}`,
    });
    void Linking.openURL(url);
  }, []);

  if (region === null && prePermission) {
    return (
      <View style={[styles.loadingContainer, { backgroundColor: c.bgBase, paddingHorizontal: 32 }]}>
        <IconMapPin size={40} color={c.brandText} strokeWidth={2} />
        <Text accessibilityRole="header" maxFontSizeMultiplier={typeCap('headline')} style={[styles.prePermissionTitle, { color: c.textPrimary }]}>{t('mapScreen.prePermissionTitle')}</Text>
        <Text maxFontSizeMultiplier={typeCap('compact')} style={[styles.loadingText, { color: c.textSecondary, textAlign: 'center' }]}>{t('mapScreen.prePermissionBody')}</Text>
        <Pressable
          testID="map-pre-permission-continue"
          onPress={continuePrePermission}
          accessibilityRole="button"
          style={({ pressed }) => [styles.prePermissionBtn, { backgroundColor: c.brandFill, opacity: pressed ? 0.82 : 1 }]}
        >
          <Text maxFontSizeMultiplier={typeCap('button')} style={[styles.prePermissionBtnLabel, { color: palette.onBrand }]}>{t('mapScreen.prePermissionContinue')}</Text>
        </Pressable>
      </View>
    );
  }

  if (region === null) {
    return (
      <View style={[styles.loadingContainer, { backgroundColor: c.bgBase }]}>
        <Spinner size="large" color={palette.brand} />
        <Text maxFontSizeMultiplier={typeCap('compact')} style={[styles.loadingText, { color: c.textSecondary }]}>{t('mapScreen.findingLocation')}</Text>
      </View>
    );
  }

  return (
    <View
      style={[styles.root, { backgroundColor: c.bgBase }]}
      onLayout={(e) => setViewSize({ width: e.nativeEvent.layout.width, height: e.nativeEvent.layout.height })}
    >
      <JChatMap
        ref={mapRef}
        mapStyleVariant={mapVariant}
        style={StyleSheet.absoluteFill}
        initialRegion={region ?? FALLBACK_REGION}
        onRegionChangeComplete={(r) => setViewRegion(r)}
        // iOS shows a region different from the one asked for (it fits it to the portrait view) and does not always
        // report it before the first gesture: read the real visible area once the map is ready, so the first
        // pill / dot decision is not taken with a wrong zoom.
        onMapReady={() => {
          // Read now, and twice more after MapKit has finished fitting the region to the view (the first read can
          // still see the region that was asked for).
          const readVisibleArea = () => {
            void mapRef.current?.getMapBoundaries().then(({ northEast, southWest }) => {
              if (!isMounted.current) return;
              setViewRegion({
                latitude: (northEast.latitude + southWest.latitude) / 2,
                longitude: (northEast.longitude + southWest.longitude) / 2,
                latitudeDelta: Math.abs(northEast.latitude - southWest.latitude),
                longitudeDelta: Math.abs(northEast.longitude - southWest.longitude),
              });
            }).catch(() => undefined);
          };
          readVisibleArea();
          setTimeout(readVisibleArea, 500);
          setTimeout(readVisibleArea, 1500);
        }}
      >
        {filtered.map((b) => (
          <BusinessPin
            key={b.id}
            mode={pinModes[b.id] ?? 'pill'}
            business={{
              id: b.id,
              name: b.name,
              lat: b.lat,
              lng: b.lng,
              icon_emoji: b.icon_emoji,
              logo_url: b.logo_url,
              icon_url: b.icon_url,
              category: b.category,
              status: b.status,
              closed: getOpenStatus(b.hours, new Date(), b.timezone) === 'closed', // grey pin while closed ('unknown' hours are not "closed")
              activeCount: b.activeCount,
            }}
            onPress={() => setSelected(b)}
          />
        ))}
        {/* TODO(Task 4.5): <MapReactionOverlay> — needs coordinate→point resolver */}
      </JChatMap>

      {Platform.OS === 'android' && statusBarTop > 0 ? (
        <View pointerEvents="none" style={[styles.statusBand, { height: statusBarTop, backgroundColor: c.bgBase }]} />
      ) : null}
      {mapFocused ? <StatusBar barStyle={mapScheme === 'light' ? 'dark-content' : 'light-content'} /> : null}

      <View
        style={[styles.overlayContainer, { paddingTop: statusBarTop + 12 }]}
        pointerEvents="box-none"
        // A sheet or the reservation form is open over the map: a screen reader must not walk the search, filters, zoom and style controls
        // behind it (H-090). iOS hides them with accessibilityElementsHidden, Android with importantForAccessibility.
        accessibilityElementsHidden={selected !== null || reserveFor !== null}
        importantForAccessibility={selected !== null || reserveFor !== null ? 'no-hide-descendants' : 'auto'}
      >
        {locationState === 'denied' && (
          <TouchableOpacity
            style={[styles.deniedBanner, { backgroundColor: palette.warning }]}
            onPress={openAppSettings}
            activeOpacity={0.8}
            accessibilityRole="button"
          >
            <Text maxFontSizeMultiplier={typeCap('caption')} style={styles.deniedBannerText}>{t('mapScreen.locationDenied')}</Text>
            <Text maxFontSizeMultiplier={typeCap('caption')} style={[styles.deniedBannerText, styles.bannerAction]}>{t('mapScreen.openSettings')}</Text>
          </TouchableOpacity>
        )}
        {locationState === 'unavailable' && (
          <TouchableOpacity
            style={[styles.deniedBanner, { backgroundColor: palette.warning }]}
            onPress={() => { void readPosition(false).then((coords) => { if (coords) centerOn(coords); }); }}
            activeOpacity={0.8}
            accessibilityRole="button"
          >
            <Text maxFontSizeMultiplier={typeCap('caption')} style={styles.deniedBannerText}>{t('mapScreen.locationUnavailable')}</Text>
          </TouchableOpacity>
        )}
        {businessesError && (
          <TouchableOpacity
            style={[styles.deniedBanner, { backgroundColor: palette.danger }]}
            onPress={() => { void loadBusinesses(); }}
            activeOpacity={0.8}
            accessibilityRole="button"
          >
            <Text maxFontSizeMultiplier={typeCap('caption')} style={styles.deniedBannerText}>{t('mapScreen.loadError')}</Text>
            <Text maxFontSizeMultiplier={typeCap('caption')} style={[styles.deniedBannerText, styles.bannerAction]}>{t('mapScreen.retry')}</Text>
          </TouchableOpacity>
        )}

        {/* A tap anywhere outside the search list closes it (under the panel, over the map). */}
        {showSearchList ? (
          <Pressable
            testID="map-search-backdrop"
            accessible={false}
            style={StyleSheet.absoluteFill}
            onPress={() => { Keyboard.dismiss(); setSearchOpen(false); }}
          />
        ) : null}

        {/* Filters (chips + advanced + search) — Task 4.6 */}
        <FilterPanel
          filters={filters}
          onChange={setFilters}
          // "N places near you" is a distance claim: without a position (permission denied / no fix) it is not shown (H-043).
          resultCount={userCoords !== null ? filtered.length : undefined}
          hasLocation={userCoords !== null}
          categories={categoryOptions}
          onSearchFocus={() => { if (filters.searchQuery.trim() !== '') setSearchOpen(true); }}
          belowSearch={
            showSearchList ? (
              <MapSearchResults
                query={debouncedQuery}
                results={searchResults}
                distanceLabel={searchDistanceLabel}
                onSelect={selectSearchResult}
              />
            ) : null
          }
        />

        {/* Zoom controls — in-flow, right-aligned, sits just below FilterPanel */}
        <View style={styles.zoomRow} pointerEvents="box-none">
          <View style={[styles.zoomControls, { backgroundColor: c.bgSurface, borderColor: c.borderSubtle }]}>
            <TouchableOpacity
              style={styles.zoomBtn}
              onPress={() => void handleZoom(1)}
              activeOpacity={0.7}
              accessibilityRole="button"
              accessibilityLabel={t('mapScreen.zoomInA11y')}
            >
              <IconPlus size={20} color={c.textSecondary} strokeWidth={1.75} />
            </TouchableOpacity>
            <View style={[styles.zoomDivider, { backgroundColor: c.borderSubtle }]} />
            <TouchableOpacity
              style={styles.zoomBtn}
              onPress={() => void handleZoom(-1)}
              activeOpacity={0.7}
              accessibilityRole="button"
              accessibilityLabel={t('mapScreen.zoomOutA11y')}
            >
              <IconMinus size={20} color={c.textSecondary} strokeWidth={1.75} />
            </TouchableOpacity>
          </View>
          <TouchableOpacity
            style={[styles.locateBtn, { backgroundColor: c.bgSurface, borderColor: c.borderSubtle }]}
            onPress={() => void recenterToUser()}
            activeOpacity={0.7}
            accessibilityRole="button"
            accessibilityLabel={t('mapScreen.centerOnLocationA11y')}
          >
            <IconCurrentLocation size={20} color={palette.brand} strokeWidth={1.75} />
          </TouchableOpacity>
        </View>

        {/* A tap anywhere outside the open style picker closes it (under the picker, over the map and the panel). */}
        {styleOpen ? (
          <Pressable
            testID="map-style-backdrop"
            accessible={false}
            style={StyleSheet.absoluteFill}
            onPress={() => setStyleOpen(false)}
          />
        ) : null}

        {/* Style switcher — absolute bottom-right; folded to the current style's icon until tapped */}
        <View
          style={[
            styles.styleSwitcher,
            {
              bottom: 68 + 26 + 12 + insets.bottom + homeBarInset,
              backgroundColor: c.bgSurface,
              borderColor: c.borderSubtle,
            },
            !styleOpen && styles.styleSwitcherFolded,
          ]}
        >
          {styleOpen ? (
            STYLE_OPTIONS.map(({ variant, Icon }, idx) => {
              const isActive = mapVariant === variant;
              return (
                <TouchableOpacity
                  key={variant}
                  style={[styles.styleBtn, isActive && { backgroundColor: palette.brandLight }, idx < STYLE_OPTIONS.length - 1 && { borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.borderSubtle }]}
                  onPress={() => { setMapVariant(variant); setStyleOpen(false); }}
                  activeOpacity={0.7}
                  accessibilityRole="button"
                  accessibilityState={{ selected: isActive }}
                  accessibilityLabel={t('mapScreen.mapStyleA11y', { style: styleLabels[variant] })}
                >
                  <Icon size={18} color={isActive ? palette.brand : c.textSecondary} strokeWidth={isActive ? 2.5 : 1.75} />
                  <Text maxFontSizeMultiplier={typeCap('caption')} style={[styles.styleBtnLabel, { color: isActive ? c.textPrimary : c.textSecondary }]}>{styleLabels[variant]}</Text>
                </TouchableOpacity>
              );
            })
          ) : (
            <TouchableOpacity
              testID="map-style-toggle"
              style={styles.styleToggle}
              onPress={() => setStyleOpen(true)}
              activeOpacity={0.7}
              accessibilityRole="button"
              accessibilityState={{ expanded: false }}
              accessibilityLabel={t('mapScreen.mapStyleToggleA11y', { style: styleLabels[mapVariant] })}
            >
              {(() => {
                const Current = STYLE_OPTIONS.find((o) => o.variant === mapVariant)?.Icon ?? IconMap;
                return <Current size={20} color={palette.brand} strokeWidth={2} />;
              })()}
            </TouchableOpacity>
          )}
        </View>
      </View>

      {/* Business preview bottom sheet (Task 2.3) */}
      {/* H-085: while the reservation form is open the card is only hidden (selected stays), so Back / Close there returns to the card */}
      <AppModal visible={!!selected && reserveFor === null} transparent animationType="slide" onRequestClose={() => setSelected(null)}>
        <View style={styles.sheetBackdrop} accessibilityViewIsModal>
          <TouchableOpacity accessible={false} style={styles.sheetDismiss} activeOpacity={1} onPress={() => setSelected(null)} />
          <View style={[styles.sheetBody, { backgroundColor: c.bgBase, paddingBottom: insets.bottom + 8 }]}>
            {selected && (
              <BusinessPreviewCard
                business={{
                  id: selected.id, name: selected.name, category: selected.category,
                  icon_emoji: selected.icon_emoji, icon_url: selected.icon_url, logo_url: selected.logo_url, cover_url: selected.cover_url, hours: selected.hours,
                  address: selected.address, lat: selected.lat, lng: selected.lng,
                  description: selected.description, geofence_radius_m: selected.geofence_radius_m,
                  distance: selectedGeo.distance, distance_m: selectedGeo.distance_m,
                  rating: selected.rating, active_count: selected.activeCount,
                  // has_active_offers is not passed: the feed does not tell by venue yet, so no red dot.
                }}
                inside_radius={selectedGeo.inside_radius}
                onClose={() => setSelected(null)}
                onOffers={() => {
                  // NOTE: the Offers feed is not filtered by venue yet; this opens the general feed.
                  setSelected(null);
                  navigation.navigate('Offers');
                }}
                onReserve={(businessId) => {
                  setReserveFor(businessId);
                }}
                onEnterChat={(businessId) => {
                  void (async () => {
                    // ChatRoom expects a ROOM id; resolve the business's main room.
                    const roomId = await resolveMainRoomId(businessId);
                    setSelected(null);
                    navigation.navigate('ChatRoom', { id: roomId ?? businessId, entryNonce: newEntryNonce() });
                  })();
                }}
                onViewMenu={(id) => { setSelected(null); navigation.navigate('Menu', { businessId: id, businessName: selected.name }); }}
                onNavigate={handleNavigate}
                onShare={() => {
                  const handle = selected.slug ?? selected.id;
                  const url = `https://jchat.cloud/b/${handle}`;
                  void shareContent({ message: `${selected.name} — ${url}`, url });
                }}
              />
            )}
          </View>
        </View>
      </AppModal>

      {/* Reservation form (ReservationScreen), full screen, opened from the card's Reserve button */}
      <AppModal visible={reserveFor !== null} animationType="slide" onRequestClose={() => setReserveFor(null)}>
        <View accessibilityViewIsModal style={{ flex: 1, backgroundColor: c.bgBase, paddingTop: insets.top, paddingBottom: insets.bottom }}>
          {reserveFor !== null && (
            <ReservationScreen
              businessId={reserveFor}
              onSuccess={() => { /* the form shows its own confirmation; Done calls onCancel */ }}
              onCancel={() => setReserveFor(null)}
              onViewMine={() => { setReserveFor(null); setSelected(null); navigation.navigate('MyReservations'); }}
            />
          )}
        </View>
      </AppModal>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1 },
  prePermissionTitle: { ...typeStyle('headline'), fontWeight: '700', textAlign: 'center' },
  prePermissionBtn: { alignSelf: 'stretch', minHeight: 48, borderRadius: 12, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 16, marginTop: 8 },
  prePermissionBtnLabel: { ...typeStyle('button'), fontWeight: '600' },
  loadingContainer: { flex: 1, alignItems: 'center', justifyContent: 'center', gap: 12 },
  loadingText: { ...typeStyle('compact') },
  statusBand: { position: 'absolute', top: 0, left: 0, right: 0, opacity: 0.9 },
  overlayContainer: { position: 'absolute', top: 0, left: 0, right: 0, bottom: 0 },
  deniedBanner: { marginHorizontal: 16, marginTop: 8, borderRadius: 10, paddingVertical: 12, paddingHorizontal: 16 },
  deniedBannerText: { color: palette.bgSurfaceLight, ...typeStyle('caption'), fontWeight: '500', textAlign: 'center' },
  bannerAction: { fontWeight: '800', marginTop: 2, textDecorationLine: 'underline' },
  styleSwitcher: {
    position: 'absolute', right: 16, borderRadius: 12,
    borderWidth: StyleSheet.hairlineWidth, overflow: 'hidden', minWidth: 92, maxWidth: '60%',
    ...Platform.select({ ios: { shadowColor: palette.bgBase, shadowOffset: { width: 0, height: 2 }, shadowOpacity: 0.15, shadowRadius: 6 }, android: { elevation: 6 } }),
  },
  // Folded: a single 48 pt button (the touch target minimum) in the same corner; the picker opens over it.
  styleSwitcherFolded: { minWidth: 0, maxWidth: undefined },
  styleToggle: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center' },
  // minHeight (never a fixed height) and a wrapping label: "Satélite" / "Normal" stay whole at large text.
  styleBtn: { flexDirection: 'row', alignItems: 'center', minHeight: 48, paddingVertical: 8, paddingHorizontal: 12, gap: 8 },
  styleBtnLabel: { ...typeStyle('caption'), fontWeight: '500', flexShrink: 1 },
  sheetBackdrop: { flex: 1, justifyContent: 'flex-end', backgroundColor: palette.scrim },
  sheetDismiss: { flex: 1 },
  // The card owns the top (its cover reaches the rounded corners) and the close button.
  sheetBody: { borderTopLeftRadius: 24, borderTopRightRadius: 24, overflow: 'hidden', maxHeight: '90%' },
  zoomRow: { alignItems: 'flex-end', marginTop: 8, marginRight: 16, pointerEvents: 'box-none' },
  zoomControls: {
    borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, overflow: 'hidden',
    ...Platform.select({ ios: { shadowColor: palette.bgBase, shadowOffset: { width: 0, height: 2 }, shadowOpacity: 0.15, shadowRadius: 6 }, android: { elevation: 6 } }),
  },
  zoomBtn: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  zoomDivider: { height: StyleSheet.hairlineWidth, marginHorizontal: 8 },
  locateBtn: {
    width: 44, height: 44, alignItems: 'center', justifyContent: 'center',
    borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, overflow: 'hidden', marginTop: 8,
    ...Platform.select({ ios: { shadowColor: palette.bgBase, shadowOffset: { width: 0, height: 2 }, shadowOpacity: 0.15, shadowRadius: 6 }, android: { elevation: 6 } }),
  },
});
