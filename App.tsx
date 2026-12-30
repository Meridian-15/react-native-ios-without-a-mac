import { useState } from 'react';
import { StatusBar } from 'expo-status-bar';
import {
  Platform,
  Pressable,
  StyleSheet,
  Text,
  View,
} from 'react-native';

declare global {
  var HermesInternal: object | null | undefined;
}

export default function App() {
  const [taps, setTaps] = useState(0);
  const engine = globalThis.HermesInternal ? 'Hermes' : 'JavaScriptCore';
  const buildMode = __DEV__ ? 'Debug (Metro)' : 'Release (Embedded JS)';

  return (
    <View style={styles.screen}>
      <StatusBar style="light" />
      <View style={styles.container}>
        <View style={styles.badge}>
          <Text style={styles.badgeText}>EXPO SDK 58 / REACT NATIVE 0.88</Text>
        </View>

        <Text style={styles.title}>Built without a Mac</Text>
        <Text style={styles.subtitle}>
          Compiled on GitHub Actions xcode-27 with the JavaScript bundle embedded
          inside the app, so no Metro server is needed.
        </Text>

        <View style={styles.card}>
          <Row label="Platform" value={`${Platform.OS} ${String(Platform.Version)}`} />
          <Row label="JS engine" value={engine} />
          <Row label="Bundle mode" value={buildMode} />
          <Row label="Taps" value={String(taps)} last />
        </View>

        <Pressable
          accessibilityRole="button"
          accessibilityLabel="Increment tap counter"
          onPress={() => setTaps((count) => count + 1)}
          style={({ pressed }) => [styles.button, pressed && styles.buttonPressed]}
        >
          <Text style={styles.buttonText}>
            {taps === 0 ? 'Tap to test React state' : `Tapped ${taps} ${taps === 1 ? 'time' : 'times'}`}
          </Text>
        </Pressable>
      </View>
    </View>
  );
}

function Row({ label, value, last = false }: { label: string; value: string; last?: boolean }) {
  return (
    <View style={[styles.row, !last && styles.rowBorder]}>
      <Text style={styles.rowLabel}>{label}</Text>
      <Text style={styles.rowValue}>{value}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
    backgroundColor: '#0F172A',
    paddingTop: 56,
    paddingBottom: 32,
  },
  container: {
    flex: 1,
    justifyContent: 'center',
    paddingHorizontal: 24,
  },
  badge: {
    alignSelf: 'flex-start',
    backgroundColor: '#1E293B',
    borderColor: '#38BDF8',
    borderWidth: 1,
    borderRadius: 999,
    paddingHorizontal: 12,
    paddingVertical: 6,
    marginBottom: 18,
  },
  badgeText: {
    color: '#7DD3FC',
    fontSize: 12,
    fontWeight: '700',
    letterSpacing: 0.8,
  },
  title: {
    color: '#F8FAFC',
    fontSize: 34,
    fontWeight: '700',
    marginBottom: 10,
  },
  subtitle: {
    color: '#CBD5E1',
    fontSize: 16,
    lineHeight: 23,
    marginBottom: 24,
  },
  card: {
    backgroundColor: '#1E293B',
    borderRadius: 16,
    borderColor: '#334155',
    borderWidth: 1,
    paddingHorizontal: 16,
    marginBottom: 24,
  },
  row: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    paddingVertical: 14,
  },
  rowBorder: {
    borderBottomColor: '#334155',
    borderBottomWidth: 1,
  },
  rowLabel: {
    color: '#94A3B8',
    fontSize: 14,
    fontWeight: '600',
  },
  rowValue: {
    color: '#F8FAFC',
    fontSize: 14,
    fontWeight: '600',
  },
  button: {
    backgroundColor: '#38BDF8',
    borderRadius: 12,
    paddingVertical: 15,
    alignItems: 'center',
  },
  buttonPressed: {
    opacity: 0.85,
  },
  buttonText: {
    color: '#0F172A',
    fontSize: 16,
    fontWeight: '700',
  },
});
