enum UsagePolicy {
  local,
  androidService,
  harmonyLocal,
  harmonyExtension,
  recovering;

  bool get hosted => this == androidService || this == harmonyExtension;
  bool get canSample => this == local || this == harmonyLocal;
  bool get syncRecording => this == harmonyExtension;
  bool get flushOnExit => this == harmonyExtension;
  bool get hasBacklog => this == harmonyLocal;
  bool get suspended => this == recovering;
}
