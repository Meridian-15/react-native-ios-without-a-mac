import { registerRootComponent } from 'expo';

import App from './App';

// registerRootComponent calls AppRegistry.registerComponent('main', () => App)
// so this entry point works in Expo Go and in native iOS builds after `npx expo prebuild`.
registerRootComponent(App);
