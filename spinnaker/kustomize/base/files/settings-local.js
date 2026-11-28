// Deck (UI) overrides, loaded after the base settings.js.
var gate = 'https://spinnaker.jhanvicars.in/api/v1';

window.spinnakerSettings.gateUrl = gate;
window.spinnakerSettings.authEndpoint = gate + '/auth/user';
window.spinnakerSettings.bakeryDetailUrl = gate + '/bakery/logs/{{context.region}}/{{context.status.resourceId}}';
window.spinnakerSettings.authEnabled = true;
window.spinnakerSettings.feature.fiatEnabled = false;

window.spinnakerSettings.feature.artifactsRewrite = true;
window.spinnakerSettings.feature.kubernetesRawResources = false;
window.spinnakerSettings.kubernetesAdHocInfraWritesEnabled = false;
window.spinnakerSettings.feature.functions = false;
