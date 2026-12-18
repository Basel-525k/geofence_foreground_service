class JsonKeys {
  @Deprecated(_unused)
  static const String zones = 'zones';
  static const String id = 'id';
  @Deprecated(_unused)
  static const String zoneId = 'zone_id';
  static const String radius = 'radius';
  static const String coordinates = 'coordinates';
  static const String latitude = 'latitude';
  static const String longitude = 'longitude';
  static const String notificationResponsivenessMs =
      'notification_responsiveness_ms';
  static const String fenceTriggers = "fence_triggers";
  static const String fenceExpirationDuration = "fence_expiration_duration";
  static const String dwellLoiteringDelay = "fence_dwell_loitering_delay";
  static const String initialTrigger = "fence_initial_trigger";
  static const String polygonMarginMeters = "polygon_margin_m";

  @Deprecated(_unused)
  static const String channelId = 'channel_id';
  @Deprecated(_unused)
  static const String contentTitle = 'content_title';
  @Deprecated(_unused)
  static const String contentText = 'content_text';
  @Deprecated(_unused)
  static const String serviceId = 'service_id';
  @Deprecated(_unused)
  static const String callbackHandle = 'callback_handle';
  @Deprecated(_unused)
  static const String isInDebugMode = 'is_in_debug_mode';
  @Deprecated(_unused)
  static const String locationUpdateMode = 'location_update_mode';

  @Deprecated(_unused)
  static const String iconData = 'icon_data';
  static const String resType = 'res_type';
  static const String resPrefix = 'res_prefix';
  static const String name = 'name';
  static const String backgroundColorRgb = 'background_color_rgb';
}

const String _unused =
    'Only used by the old method channel. Unused since 1.6.0, when the plugin moved to typed platform messages. Will be removed in 2.0.0.';
