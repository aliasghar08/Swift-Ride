// SwiftRide Cloud Functions Gen 2 Main Export
// Force redeploy & refresh IAM policies: 2026-10-07

// 1. Auth Module
export {
  registerUser,
  verifyOtp,
  setUserRole,
  deleteUserAccount,
  registerTrustedDevice,
  resolveSocialSession,
  completeSocialPhoneLink,
} from './modules/auth';

// 2. Rides Module (Lifecycle & dynamic price negotiation)
export {
  requestRide,
  submitOffer,
  acceptOffer,
  acceptPoolOffer,
  updateRideStatus,
  cancelRide,
  getRideHistory,
  scheduledRideReminders,
} from './modules/rides';

// 3. Drivers Module
export {
  toggleOnline,
  updateDriverLocation,
  getEarnings,
  requestPayout,
  subscribePlan,
  applyDriverPromoCode,
  manageDriverVehicle,
} from './modules/drivers';

// 4. Payments Module (Stripe PaymentIntents & Webhooks)
export {
  createPaymentIntent,
  confirmCashPayment,
  getPaymentMethods,
  deletePaymentMethod,
  stripeWebhook,
} from './modules/payments';

// 5. Maps Proxy Module (Routes Preferred, Places Autocomplete, Geocoding)
export { getRoute, getAutocomplete, getPlaceDetails, reverseGeocode } from './modules/maps';

// 6. Safety Module (SOS Emergency, Trip Sharing)
export { triggerSos, resolveSos, shareTrip, getSharedTrip } from './modules/safety';

// 7. Admin Module
export {
  getDashboardStats,
  verifyDriver,
  manualVerifyDriverDocument,
  getAdminRides,
  getDriverDocuments,
  runAutonomousVerificationSweep,
  backfillVerificationAuditLogs,
  adminReviewDriverVerification,
  adminUpdateConfigAndCampaigns,
} from './modules/admin';

// 8. Firestore Reactive Triggers
export {
  onRideCreated,
  onRideUpdated,
  onPaymentCreated,
  onDriverDocUploaded,
  onChatMessageCreated,
  onDriverDocumentUploaded,
} from './triggers';

// 9. Scheduled Jobs (Cloud Scheduler)
export {
  checkDriverSubscriptions,
  generateWeeklyReports,
  cleanupStaleRides,
  persistLocations,
  calibratePricingModel,
} from './scheduled';

// 9b. Analytics & Demand Heatmaps
export { updateDemandHotspots, refreshDemandHotspots } from './modules/analytics/demandHeatmap';

// 10. AI Module (Gemini Developer API + App Check)
export {
  generateEarningsInsight,
  dailyEarningsInsightSchedule,
  safetyCheckIn,
  swiftGuard,
  conversationalAssistant,
  predictVehicleMaintenance,
  weeklyMaintenanceSchedule,
  routeOptimizer,
  verifyDriverDocument,
  saveEditedCnicDetails,
  getCaptainCoPilotAdvice,
} from './modules/ai';

// 11. Neural Pricing & Trip Economics Module (Gen 2)
export { predictTripEconomics } from './modules/pricing/predictTripEconomics';