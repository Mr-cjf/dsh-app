// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'mux_machine_api.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$ApiMuxAction {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ApiMuxAction()';
}


}

/// @nodoc
class $ApiMuxActionCopyWith<$Res>  {
$ApiMuxActionCopyWith(ApiMuxAction _, $Res Function(ApiMuxAction) __);
}


/// Adds pattern-matching-related methods to [ApiMuxAction].
extension ApiMuxActionPatterns on ApiMuxAction {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ApiMuxAction_PublishState value)?  publishState,TResult Function( ApiMuxAction_CommitGeneration value)?  commitGeneration,TResult Function( ApiMuxAction_RevokeGeneration value)?  revokeGeneration,TResult Function( ApiMuxAction_CompleteWaiter value)?  completeWaiter,TResult Function( ApiMuxAction_FailWaiter value)?  failWaiter,TResult Function( ApiMuxAction_OpenLink value)?  openLink,TResult Function( ApiMuxAction_StartLink value)?  startLink,TResult Function( ApiMuxAction_OpenEvents value)?  openEvents,TResult Function( ApiMuxAction_CloseLink value)?  closeLink,TResult Function( ApiMuxAction_OpenStream value)?  openStream,TResult Function( ApiMuxAction_SendItem value)?  sendItem,TResult Function( ApiMuxAction_EndUplink value)?  endUplink,TResult Function( ApiMuxAction_CancelStream value)?  cancelStream,TResult Function( ApiMuxAction_DeliverItem value)?  deliverItem,TResult Function( ApiMuxAction_FinishStream value)?  finishStream,TResult Function( ApiMuxAction_FailStream value)?  failStream,TResult Function( ApiMuxAction_SampleJitter value)?  sampleJitter,TResult Function( ApiMuxAction_ArmTimer value)?  armTimer,TResult Function( ApiMuxAction_CancelTimer value)?  cancelTimer,TResult Function( ApiMuxAction_PublishGeneration value)?  publishGeneration,TResult Function( ApiMuxAction_PublishHostEvent value)?  publishHostEvent,TResult Function( ApiMuxAction_ReleaseObjects value)?  releaseObjects,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ApiMuxAction_PublishState() when publishState != null:
return publishState(_that);case ApiMuxAction_CommitGeneration() when commitGeneration != null:
return commitGeneration(_that);case ApiMuxAction_RevokeGeneration() when revokeGeneration != null:
return revokeGeneration(_that);case ApiMuxAction_CompleteWaiter() when completeWaiter != null:
return completeWaiter(_that);case ApiMuxAction_FailWaiter() when failWaiter != null:
return failWaiter(_that);case ApiMuxAction_OpenLink() when openLink != null:
return openLink(_that);case ApiMuxAction_StartLink() when startLink != null:
return startLink(_that);case ApiMuxAction_OpenEvents() when openEvents != null:
return openEvents(_that);case ApiMuxAction_CloseLink() when closeLink != null:
return closeLink(_that);case ApiMuxAction_OpenStream() when openStream != null:
return openStream(_that);case ApiMuxAction_SendItem() when sendItem != null:
return sendItem(_that);case ApiMuxAction_EndUplink() when endUplink != null:
return endUplink(_that);case ApiMuxAction_CancelStream() when cancelStream != null:
return cancelStream(_that);case ApiMuxAction_DeliverItem() when deliverItem != null:
return deliverItem(_that);case ApiMuxAction_FinishStream() when finishStream != null:
return finishStream(_that);case ApiMuxAction_FailStream() when failStream != null:
return failStream(_that);case ApiMuxAction_SampleJitter() when sampleJitter != null:
return sampleJitter(_that);case ApiMuxAction_ArmTimer() when armTimer != null:
return armTimer(_that);case ApiMuxAction_CancelTimer() when cancelTimer != null:
return cancelTimer(_that);case ApiMuxAction_PublishGeneration() when publishGeneration != null:
return publishGeneration(_that);case ApiMuxAction_PublishHostEvent() when publishHostEvent != null:
return publishHostEvent(_that);case ApiMuxAction_ReleaseObjects() when releaseObjects != null:
return releaseObjects(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ApiMuxAction_PublishState value)  publishState,required TResult Function( ApiMuxAction_CommitGeneration value)  commitGeneration,required TResult Function( ApiMuxAction_RevokeGeneration value)  revokeGeneration,required TResult Function( ApiMuxAction_CompleteWaiter value)  completeWaiter,required TResult Function( ApiMuxAction_FailWaiter value)  failWaiter,required TResult Function( ApiMuxAction_OpenLink value)  openLink,required TResult Function( ApiMuxAction_StartLink value)  startLink,required TResult Function( ApiMuxAction_OpenEvents value)  openEvents,required TResult Function( ApiMuxAction_CloseLink value)  closeLink,required TResult Function( ApiMuxAction_OpenStream value)  openStream,required TResult Function( ApiMuxAction_SendItem value)  sendItem,required TResult Function( ApiMuxAction_EndUplink value)  endUplink,required TResult Function( ApiMuxAction_CancelStream value)  cancelStream,required TResult Function( ApiMuxAction_DeliverItem value)  deliverItem,required TResult Function( ApiMuxAction_FinishStream value)  finishStream,required TResult Function( ApiMuxAction_FailStream value)  failStream,required TResult Function( ApiMuxAction_SampleJitter value)  sampleJitter,required TResult Function( ApiMuxAction_ArmTimer value)  armTimer,required TResult Function( ApiMuxAction_CancelTimer value)  cancelTimer,required TResult Function( ApiMuxAction_PublishGeneration value)  publishGeneration,required TResult Function( ApiMuxAction_PublishHostEvent value)  publishHostEvent,required TResult Function( ApiMuxAction_ReleaseObjects value)  releaseObjects,}){
final _that = this;
switch (_that) {
case ApiMuxAction_PublishState():
return publishState(_that);case ApiMuxAction_CommitGeneration():
return commitGeneration(_that);case ApiMuxAction_RevokeGeneration():
return revokeGeneration(_that);case ApiMuxAction_CompleteWaiter():
return completeWaiter(_that);case ApiMuxAction_FailWaiter():
return failWaiter(_that);case ApiMuxAction_OpenLink():
return openLink(_that);case ApiMuxAction_StartLink():
return startLink(_that);case ApiMuxAction_OpenEvents():
return openEvents(_that);case ApiMuxAction_CloseLink():
return closeLink(_that);case ApiMuxAction_OpenStream():
return openStream(_that);case ApiMuxAction_SendItem():
return sendItem(_that);case ApiMuxAction_EndUplink():
return endUplink(_that);case ApiMuxAction_CancelStream():
return cancelStream(_that);case ApiMuxAction_DeliverItem():
return deliverItem(_that);case ApiMuxAction_FinishStream():
return finishStream(_that);case ApiMuxAction_FailStream():
return failStream(_that);case ApiMuxAction_SampleJitter():
return sampleJitter(_that);case ApiMuxAction_ArmTimer():
return armTimer(_that);case ApiMuxAction_CancelTimer():
return cancelTimer(_that);case ApiMuxAction_PublishGeneration():
return publishGeneration(_that);case ApiMuxAction_PublishHostEvent():
return publishHostEvent(_that);case ApiMuxAction_ReleaseObjects():
return releaseObjects(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ApiMuxAction_PublishState value)?  publishState,TResult? Function( ApiMuxAction_CommitGeneration value)?  commitGeneration,TResult? Function( ApiMuxAction_RevokeGeneration value)?  revokeGeneration,TResult? Function( ApiMuxAction_CompleteWaiter value)?  completeWaiter,TResult? Function( ApiMuxAction_FailWaiter value)?  failWaiter,TResult? Function( ApiMuxAction_OpenLink value)?  openLink,TResult? Function( ApiMuxAction_StartLink value)?  startLink,TResult? Function( ApiMuxAction_OpenEvents value)?  openEvents,TResult? Function( ApiMuxAction_CloseLink value)?  closeLink,TResult? Function( ApiMuxAction_OpenStream value)?  openStream,TResult? Function( ApiMuxAction_SendItem value)?  sendItem,TResult? Function( ApiMuxAction_EndUplink value)?  endUplink,TResult? Function( ApiMuxAction_CancelStream value)?  cancelStream,TResult? Function( ApiMuxAction_DeliverItem value)?  deliverItem,TResult? Function( ApiMuxAction_FinishStream value)?  finishStream,TResult? Function( ApiMuxAction_FailStream value)?  failStream,TResult? Function( ApiMuxAction_SampleJitter value)?  sampleJitter,TResult? Function( ApiMuxAction_ArmTimer value)?  armTimer,TResult? Function( ApiMuxAction_CancelTimer value)?  cancelTimer,TResult? Function( ApiMuxAction_PublishGeneration value)?  publishGeneration,TResult? Function( ApiMuxAction_PublishHostEvent value)?  publishHostEvent,TResult? Function( ApiMuxAction_ReleaseObjects value)?  releaseObjects,}){
final _that = this;
switch (_that) {
case ApiMuxAction_PublishState() when publishState != null:
return publishState(_that);case ApiMuxAction_CommitGeneration() when commitGeneration != null:
return commitGeneration(_that);case ApiMuxAction_RevokeGeneration() when revokeGeneration != null:
return revokeGeneration(_that);case ApiMuxAction_CompleteWaiter() when completeWaiter != null:
return completeWaiter(_that);case ApiMuxAction_FailWaiter() when failWaiter != null:
return failWaiter(_that);case ApiMuxAction_OpenLink() when openLink != null:
return openLink(_that);case ApiMuxAction_StartLink() when startLink != null:
return startLink(_that);case ApiMuxAction_OpenEvents() when openEvents != null:
return openEvents(_that);case ApiMuxAction_CloseLink() when closeLink != null:
return closeLink(_that);case ApiMuxAction_OpenStream() when openStream != null:
return openStream(_that);case ApiMuxAction_SendItem() when sendItem != null:
return sendItem(_that);case ApiMuxAction_EndUplink() when endUplink != null:
return endUplink(_that);case ApiMuxAction_CancelStream() when cancelStream != null:
return cancelStream(_that);case ApiMuxAction_DeliverItem() when deliverItem != null:
return deliverItem(_that);case ApiMuxAction_FinishStream() when finishStream != null:
return finishStream(_that);case ApiMuxAction_FailStream() when failStream != null:
return failStream(_that);case ApiMuxAction_SampleJitter() when sampleJitter != null:
return sampleJitter(_that);case ApiMuxAction_ArmTimer() when armTimer != null:
return armTimer(_that);case ApiMuxAction_CancelTimer() when cancelTimer != null:
return cancelTimer(_that);case ApiMuxAction_PublishGeneration() when publishGeneration != null:
return publishGeneration(_that);case ApiMuxAction_PublishHostEvent() when publishHostEvent != null:
return publishHostEvent(_that);case ApiMuxAction_ReleaseObjects() when releaseObjects != null:
return releaseObjects(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( ApiMuxConnectionState field0)?  publishState,TResult Function( ApiMuxGenerationInfo field0)?  commitGeneration,TResult Function( BigInt field0)?  revokeGeneration,TResult Function( BigInt waiter,  ApiMuxGenerationInfo generation)?  completeWaiter,TResult Function( BigInt waiter,  ApiMuxError error)?  failWaiter,TResult Function( BigInt attempt,  BigInt link,  BigInt effect)?  openLink,TResult Function( BigInt link,  BigInt effect)?  startLink,TResult Function( BigInt link,  String stream,  BigInt effect)?  openEvents,TResult Function( BigInt link,  BigInt effect,  int code,  String reason)?  closeLink,TResult Function( BigInt link,  String stream,  String endpoint,  BigInt payload,  BigInt effect)?  openStream,TResult Function( BigInt link,  String stream,  BigInt value,  BigInt effect)?  sendItem,TResult Function( BigInt link,  String stream,  BigInt effect)?  endUplink,TResult Function( BigInt link,  String stream,  BigInt effect)?  cancelStream,TResult Function( String stream,  ApiMuxPayload value)?  deliverItem,TResult Function( String field0)?  finishStream,TResult Function( String stream,  ApiMuxError error)?  failStream,TResult Function( BigInt field0)?  sampleJitter,TResult Function( BigInt timer,  BigInt deadlineMicros,  ApiMuxTimerPurpose purpose)?  armTimer,TResult Function( BigInt field0)?  cancelTimer,TResult Function( ApiMuxGenerationInfo info,  BigInt ticket)?  publishGeneration,TResult Function( BigInt event,  BigInt? generation,  BigInt ticket)?  publishHostEvent,TResult Function( Uint64List field0)?  releaseObjects,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ApiMuxAction_PublishState() when publishState != null:
return publishState(_that.field0);case ApiMuxAction_CommitGeneration() when commitGeneration != null:
return commitGeneration(_that.field0);case ApiMuxAction_RevokeGeneration() when revokeGeneration != null:
return revokeGeneration(_that.field0);case ApiMuxAction_CompleteWaiter() when completeWaiter != null:
return completeWaiter(_that.waiter,_that.generation);case ApiMuxAction_FailWaiter() when failWaiter != null:
return failWaiter(_that.waiter,_that.error);case ApiMuxAction_OpenLink() when openLink != null:
return openLink(_that.attempt,_that.link,_that.effect);case ApiMuxAction_StartLink() when startLink != null:
return startLink(_that.link,_that.effect);case ApiMuxAction_OpenEvents() when openEvents != null:
return openEvents(_that.link,_that.stream,_that.effect);case ApiMuxAction_CloseLink() when closeLink != null:
return closeLink(_that.link,_that.effect,_that.code,_that.reason);case ApiMuxAction_OpenStream() when openStream != null:
return openStream(_that.link,_that.stream,_that.endpoint,_that.payload,_that.effect);case ApiMuxAction_SendItem() when sendItem != null:
return sendItem(_that.link,_that.stream,_that.value,_that.effect);case ApiMuxAction_EndUplink() when endUplink != null:
return endUplink(_that.link,_that.stream,_that.effect);case ApiMuxAction_CancelStream() when cancelStream != null:
return cancelStream(_that.link,_that.stream,_that.effect);case ApiMuxAction_DeliverItem() when deliverItem != null:
return deliverItem(_that.stream,_that.value);case ApiMuxAction_FinishStream() when finishStream != null:
return finishStream(_that.field0);case ApiMuxAction_FailStream() when failStream != null:
return failStream(_that.stream,_that.error);case ApiMuxAction_SampleJitter() when sampleJitter != null:
return sampleJitter(_that.field0);case ApiMuxAction_ArmTimer() when armTimer != null:
return armTimer(_that.timer,_that.deadlineMicros,_that.purpose);case ApiMuxAction_CancelTimer() when cancelTimer != null:
return cancelTimer(_that.field0);case ApiMuxAction_PublishGeneration() when publishGeneration != null:
return publishGeneration(_that.info,_that.ticket);case ApiMuxAction_PublishHostEvent() when publishHostEvent != null:
return publishHostEvent(_that.event,_that.generation,_that.ticket);case ApiMuxAction_ReleaseObjects() when releaseObjects != null:
return releaseObjects(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( ApiMuxConnectionState field0)  publishState,required TResult Function( ApiMuxGenerationInfo field0)  commitGeneration,required TResult Function( BigInt field0)  revokeGeneration,required TResult Function( BigInt waiter,  ApiMuxGenerationInfo generation)  completeWaiter,required TResult Function( BigInt waiter,  ApiMuxError error)  failWaiter,required TResult Function( BigInt attempt,  BigInt link,  BigInt effect)  openLink,required TResult Function( BigInt link,  BigInt effect)  startLink,required TResult Function( BigInt link,  String stream,  BigInt effect)  openEvents,required TResult Function( BigInt link,  BigInt effect,  int code,  String reason)  closeLink,required TResult Function( BigInt link,  String stream,  String endpoint,  BigInt payload,  BigInt effect)  openStream,required TResult Function( BigInt link,  String stream,  BigInt value,  BigInt effect)  sendItem,required TResult Function( BigInt link,  String stream,  BigInt effect)  endUplink,required TResult Function( BigInt link,  String stream,  BigInt effect)  cancelStream,required TResult Function( String stream,  ApiMuxPayload value)  deliverItem,required TResult Function( String field0)  finishStream,required TResult Function( String stream,  ApiMuxError error)  failStream,required TResult Function( BigInt field0)  sampleJitter,required TResult Function( BigInt timer,  BigInt deadlineMicros,  ApiMuxTimerPurpose purpose)  armTimer,required TResult Function( BigInt field0)  cancelTimer,required TResult Function( ApiMuxGenerationInfo info,  BigInt ticket)  publishGeneration,required TResult Function( BigInt event,  BigInt? generation,  BigInt ticket)  publishHostEvent,required TResult Function( Uint64List field0)  releaseObjects,}) {final _that = this;
switch (_that) {
case ApiMuxAction_PublishState():
return publishState(_that.field0);case ApiMuxAction_CommitGeneration():
return commitGeneration(_that.field0);case ApiMuxAction_RevokeGeneration():
return revokeGeneration(_that.field0);case ApiMuxAction_CompleteWaiter():
return completeWaiter(_that.waiter,_that.generation);case ApiMuxAction_FailWaiter():
return failWaiter(_that.waiter,_that.error);case ApiMuxAction_OpenLink():
return openLink(_that.attempt,_that.link,_that.effect);case ApiMuxAction_StartLink():
return startLink(_that.link,_that.effect);case ApiMuxAction_OpenEvents():
return openEvents(_that.link,_that.stream,_that.effect);case ApiMuxAction_CloseLink():
return closeLink(_that.link,_that.effect,_that.code,_that.reason);case ApiMuxAction_OpenStream():
return openStream(_that.link,_that.stream,_that.endpoint,_that.payload,_that.effect);case ApiMuxAction_SendItem():
return sendItem(_that.link,_that.stream,_that.value,_that.effect);case ApiMuxAction_EndUplink():
return endUplink(_that.link,_that.stream,_that.effect);case ApiMuxAction_CancelStream():
return cancelStream(_that.link,_that.stream,_that.effect);case ApiMuxAction_DeliverItem():
return deliverItem(_that.stream,_that.value);case ApiMuxAction_FinishStream():
return finishStream(_that.field0);case ApiMuxAction_FailStream():
return failStream(_that.stream,_that.error);case ApiMuxAction_SampleJitter():
return sampleJitter(_that.field0);case ApiMuxAction_ArmTimer():
return armTimer(_that.timer,_that.deadlineMicros,_that.purpose);case ApiMuxAction_CancelTimer():
return cancelTimer(_that.field0);case ApiMuxAction_PublishGeneration():
return publishGeneration(_that.info,_that.ticket);case ApiMuxAction_PublishHostEvent():
return publishHostEvent(_that.event,_that.generation,_that.ticket);case ApiMuxAction_ReleaseObjects():
return releaseObjects(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( ApiMuxConnectionState field0)?  publishState,TResult? Function( ApiMuxGenerationInfo field0)?  commitGeneration,TResult? Function( BigInt field0)?  revokeGeneration,TResult? Function( BigInt waiter,  ApiMuxGenerationInfo generation)?  completeWaiter,TResult? Function( BigInt waiter,  ApiMuxError error)?  failWaiter,TResult? Function( BigInt attempt,  BigInt link,  BigInt effect)?  openLink,TResult? Function( BigInt link,  BigInt effect)?  startLink,TResult? Function( BigInt link,  String stream,  BigInt effect)?  openEvents,TResult? Function( BigInt link,  BigInt effect,  int code,  String reason)?  closeLink,TResult? Function( BigInt link,  String stream,  String endpoint,  BigInt payload,  BigInt effect)?  openStream,TResult? Function( BigInt link,  String stream,  BigInt value,  BigInt effect)?  sendItem,TResult? Function( BigInt link,  String stream,  BigInt effect)?  endUplink,TResult? Function( BigInt link,  String stream,  BigInt effect)?  cancelStream,TResult? Function( String stream,  ApiMuxPayload value)?  deliverItem,TResult? Function( String field0)?  finishStream,TResult? Function( String stream,  ApiMuxError error)?  failStream,TResult? Function( BigInt field0)?  sampleJitter,TResult? Function( BigInt timer,  BigInt deadlineMicros,  ApiMuxTimerPurpose purpose)?  armTimer,TResult? Function( BigInt field0)?  cancelTimer,TResult? Function( ApiMuxGenerationInfo info,  BigInt ticket)?  publishGeneration,TResult? Function( BigInt event,  BigInt? generation,  BigInt ticket)?  publishHostEvent,TResult? Function( Uint64List field0)?  releaseObjects,}) {final _that = this;
switch (_that) {
case ApiMuxAction_PublishState() when publishState != null:
return publishState(_that.field0);case ApiMuxAction_CommitGeneration() when commitGeneration != null:
return commitGeneration(_that.field0);case ApiMuxAction_RevokeGeneration() when revokeGeneration != null:
return revokeGeneration(_that.field0);case ApiMuxAction_CompleteWaiter() when completeWaiter != null:
return completeWaiter(_that.waiter,_that.generation);case ApiMuxAction_FailWaiter() when failWaiter != null:
return failWaiter(_that.waiter,_that.error);case ApiMuxAction_OpenLink() when openLink != null:
return openLink(_that.attempt,_that.link,_that.effect);case ApiMuxAction_StartLink() when startLink != null:
return startLink(_that.link,_that.effect);case ApiMuxAction_OpenEvents() when openEvents != null:
return openEvents(_that.link,_that.stream,_that.effect);case ApiMuxAction_CloseLink() when closeLink != null:
return closeLink(_that.link,_that.effect,_that.code,_that.reason);case ApiMuxAction_OpenStream() when openStream != null:
return openStream(_that.link,_that.stream,_that.endpoint,_that.payload,_that.effect);case ApiMuxAction_SendItem() when sendItem != null:
return sendItem(_that.link,_that.stream,_that.value,_that.effect);case ApiMuxAction_EndUplink() when endUplink != null:
return endUplink(_that.link,_that.stream,_that.effect);case ApiMuxAction_CancelStream() when cancelStream != null:
return cancelStream(_that.link,_that.stream,_that.effect);case ApiMuxAction_DeliverItem() when deliverItem != null:
return deliverItem(_that.stream,_that.value);case ApiMuxAction_FinishStream() when finishStream != null:
return finishStream(_that.field0);case ApiMuxAction_FailStream() when failStream != null:
return failStream(_that.stream,_that.error);case ApiMuxAction_SampleJitter() when sampleJitter != null:
return sampleJitter(_that.field0);case ApiMuxAction_ArmTimer() when armTimer != null:
return armTimer(_that.timer,_that.deadlineMicros,_that.purpose);case ApiMuxAction_CancelTimer() when cancelTimer != null:
return cancelTimer(_that.field0);case ApiMuxAction_PublishGeneration() when publishGeneration != null:
return publishGeneration(_that.info,_that.ticket);case ApiMuxAction_PublishHostEvent() when publishHostEvent != null:
return publishHostEvent(_that.event,_that.generation,_that.ticket);case ApiMuxAction_ReleaseObjects() when releaseObjects != null:
return releaseObjects(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class ApiMuxAction_PublishState extends ApiMuxAction {
  const ApiMuxAction_PublishState(this.field0): super._();
  

 final  ApiMuxConnectionState field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_PublishStateCopyWith<ApiMuxAction_PublishState> get copyWith => _$ApiMuxAction_PublishStateCopyWithImpl<ApiMuxAction_PublishState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_PublishState&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.publishState(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_PublishStateCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_PublishStateCopyWith(ApiMuxAction_PublishState value, $Res Function(ApiMuxAction_PublishState) _then) = _$ApiMuxAction_PublishStateCopyWithImpl;
@useResult
$Res call({
 ApiMuxConnectionState field0
});




}
/// @nodoc
class _$ApiMuxAction_PublishStateCopyWithImpl<$Res>
    implements $ApiMuxAction_PublishStateCopyWith<$Res> {
  _$ApiMuxAction_PublishStateCopyWithImpl(this._self, this._then);

  final ApiMuxAction_PublishState _self;
  final $Res Function(ApiMuxAction_PublishState) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_PublishState(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as ApiMuxConnectionState,
  ));
}


}

/// @nodoc


class ApiMuxAction_CommitGeneration extends ApiMuxAction {
  const ApiMuxAction_CommitGeneration(this.field0): super._();
  

 final  ApiMuxGenerationInfo field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_CommitGenerationCopyWith<ApiMuxAction_CommitGeneration> get copyWith => _$ApiMuxAction_CommitGenerationCopyWithImpl<ApiMuxAction_CommitGeneration>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_CommitGeneration&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.commitGeneration(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_CommitGenerationCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_CommitGenerationCopyWith(ApiMuxAction_CommitGeneration value, $Res Function(ApiMuxAction_CommitGeneration) _then) = _$ApiMuxAction_CommitGenerationCopyWithImpl;
@useResult
$Res call({
 ApiMuxGenerationInfo field0
});




}
/// @nodoc
class _$ApiMuxAction_CommitGenerationCopyWithImpl<$Res>
    implements $ApiMuxAction_CommitGenerationCopyWith<$Res> {
  _$ApiMuxAction_CommitGenerationCopyWithImpl(this._self, this._then);

  final ApiMuxAction_CommitGeneration _self;
  final $Res Function(ApiMuxAction_CommitGeneration) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_CommitGeneration(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as ApiMuxGenerationInfo,
  ));
}


}

/// @nodoc


class ApiMuxAction_RevokeGeneration extends ApiMuxAction {
  const ApiMuxAction_RevokeGeneration(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_RevokeGenerationCopyWith<ApiMuxAction_RevokeGeneration> get copyWith => _$ApiMuxAction_RevokeGenerationCopyWithImpl<ApiMuxAction_RevokeGeneration>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_RevokeGeneration&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.revokeGeneration(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_RevokeGenerationCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_RevokeGenerationCopyWith(ApiMuxAction_RevokeGeneration value, $Res Function(ApiMuxAction_RevokeGeneration) _then) = _$ApiMuxAction_RevokeGenerationCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$ApiMuxAction_RevokeGenerationCopyWithImpl<$Res>
    implements $ApiMuxAction_RevokeGenerationCopyWith<$Res> {
  _$ApiMuxAction_RevokeGenerationCopyWithImpl(this._self, this._then);

  final ApiMuxAction_RevokeGeneration _self;
  final $Res Function(ApiMuxAction_RevokeGeneration) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_RevokeGeneration(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_CompleteWaiter extends ApiMuxAction {
  const ApiMuxAction_CompleteWaiter({required this.waiter, required this.generation}): super._();
  

 final  BigInt waiter;
 final  ApiMuxGenerationInfo generation;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_CompleteWaiterCopyWith<ApiMuxAction_CompleteWaiter> get copyWith => _$ApiMuxAction_CompleteWaiterCopyWithImpl<ApiMuxAction_CompleteWaiter>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_CompleteWaiter&&(identical(other.waiter, waiter) || other.waiter == waiter)&&(identical(other.generation, generation) || other.generation == generation));
}


@override
int get hashCode {
    return Object.hash(runtimeType,waiter,generation);
}

@override
String toString() {
    return 'ApiMuxAction.completeWaiter(waiter: $waiter, generation: $generation)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_CompleteWaiterCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_CompleteWaiterCopyWith(ApiMuxAction_CompleteWaiter value, $Res Function(ApiMuxAction_CompleteWaiter) _then) = _$ApiMuxAction_CompleteWaiterCopyWithImpl;
@useResult
$Res call({
 BigInt waiter, ApiMuxGenerationInfo generation
});




}
/// @nodoc
class _$ApiMuxAction_CompleteWaiterCopyWithImpl<$Res>
    implements $ApiMuxAction_CompleteWaiterCopyWith<$Res> {
  _$ApiMuxAction_CompleteWaiterCopyWithImpl(this._self, this._then);

  final ApiMuxAction_CompleteWaiter _self;
  final $Res Function(ApiMuxAction_CompleteWaiter) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? waiter = null,Object? generation = null,}) {
  return _then(ApiMuxAction_CompleteWaiter(
waiter: null == waiter ? _self.waiter : waiter // ignore: cast_nullable_to_non_nullable
as BigInt,generation: null == generation ? _self.generation : generation // ignore: cast_nullable_to_non_nullable
as ApiMuxGenerationInfo,
  ));
}


}

/// @nodoc


class ApiMuxAction_FailWaiter extends ApiMuxAction {
  const ApiMuxAction_FailWaiter({required this.waiter, required this.error}): super._();
  

 final  BigInt waiter;
 final  ApiMuxError error;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_FailWaiterCopyWith<ApiMuxAction_FailWaiter> get copyWith => _$ApiMuxAction_FailWaiterCopyWithImpl<ApiMuxAction_FailWaiter>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_FailWaiter&&(identical(other.waiter, waiter) || other.waiter == waiter)&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode {
    return Object.hash(runtimeType,waiter,error);
}

@override
String toString() {
    return 'ApiMuxAction.failWaiter(waiter: $waiter, error: $error)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_FailWaiterCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_FailWaiterCopyWith(ApiMuxAction_FailWaiter value, $Res Function(ApiMuxAction_FailWaiter) _then) = _$ApiMuxAction_FailWaiterCopyWithImpl;
@useResult
$Res call({
 BigInt waiter, ApiMuxError error
});




}
/// @nodoc
class _$ApiMuxAction_FailWaiterCopyWithImpl<$Res>
    implements $ApiMuxAction_FailWaiterCopyWith<$Res> {
  _$ApiMuxAction_FailWaiterCopyWithImpl(this._self, this._then);

  final ApiMuxAction_FailWaiter _self;
  final $Res Function(ApiMuxAction_FailWaiter) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? waiter = null,Object? error = null,}) {
  return _then(ApiMuxAction_FailWaiter(
waiter: null == waiter ? _self.waiter : waiter // ignore: cast_nullable_to_non_nullable
as BigInt,error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as ApiMuxError,
  ));
}


}

/// @nodoc


class ApiMuxAction_OpenLink extends ApiMuxAction {
  const ApiMuxAction_OpenLink({required this.attempt, required this.link, required this.effect}): super._();
  

 final  BigInt attempt;
 final  BigInt link;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_OpenLinkCopyWith<ApiMuxAction_OpenLink> get copyWith => _$ApiMuxAction_OpenLinkCopyWithImpl<ApiMuxAction_OpenLink>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_OpenLink&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.link, link) || other.link == link)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,attempt,link,effect);
}

@override
String toString() {
    return 'ApiMuxAction.openLink(attempt: $attempt, link: $link, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_OpenLinkCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_OpenLinkCopyWith(ApiMuxAction_OpenLink value, $Res Function(ApiMuxAction_OpenLink) _then) = _$ApiMuxAction_OpenLinkCopyWithImpl;
@useResult
$Res call({
 BigInt attempt, BigInt link, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_OpenLinkCopyWithImpl<$Res>
    implements $ApiMuxAction_OpenLinkCopyWith<$Res> {
  _$ApiMuxAction_OpenLinkCopyWithImpl(this._self, this._then);

  final ApiMuxAction_OpenLink _self;
  final $Res Function(ApiMuxAction_OpenLink) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? attempt = null,Object? link = null,Object? effect = null,}) {
  return _then(ApiMuxAction_OpenLink(
attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as BigInt,link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_StartLink extends ApiMuxAction {
  const ApiMuxAction_StartLink({required this.link, required this.effect}): super._();
  

 final  BigInt link;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_StartLinkCopyWith<ApiMuxAction_StartLink> get copyWith => _$ApiMuxAction_StartLinkCopyWithImpl<ApiMuxAction_StartLink>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_StartLink&&(identical(other.link, link) || other.link == link)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,effect);
}

@override
String toString() {
    return 'ApiMuxAction.startLink(link: $link, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_StartLinkCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_StartLinkCopyWith(ApiMuxAction_StartLink value, $Res Function(ApiMuxAction_StartLink) _then) = _$ApiMuxAction_StartLinkCopyWithImpl;
@useResult
$Res call({
 BigInt link, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_StartLinkCopyWithImpl<$Res>
    implements $ApiMuxAction_StartLinkCopyWith<$Res> {
  _$ApiMuxAction_StartLinkCopyWithImpl(this._self, this._then);

  final ApiMuxAction_StartLink _self;
  final $Res Function(ApiMuxAction_StartLink) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? effect = null,}) {
  return _then(ApiMuxAction_StartLink(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_OpenEvents extends ApiMuxAction {
  const ApiMuxAction_OpenEvents({required this.link, required this.stream, required this.effect}): super._();
  

 final  BigInt link;
 final  String stream;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_OpenEventsCopyWith<ApiMuxAction_OpenEvents> get copyWith => _$ApiMuxAction_OpenEventsCopyWithImpl<ApiMuxAction_OpenEvents>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_OpenEvents&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,stream,effect);
}

@override
String toString() {
    return 'ApiMuxAction.openEvents(link: $link, stream: $stream, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_OpenEventsCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_OpenEventsCopyWith(ApiMuxAction_OpenEvents value, $Res Function(ApiMuxAction_OpenEvents) _then) = _$ApiMuxAction_OpenEventsCopyWithImpl;
@useResult
$Res call({
 BigInt link, String stream, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_OpenEventsCopyWithImpl<$Res>
    implements $ApiMuxAction_OpenEventsCopyWith<$Res> {
  _$ApiMuxAction_OpenEventsCopyWithImpl(this._self, this._then);

  final ApiMuxAction_OpenEvents _self;
  final $Res Function(ApiMuxAction_OpenEvents) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? stream = null,Object? effect = null,}) {
  return _then(ApiMuxAction_OpenEvents(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_CloseLink extends ApiMuxAction {
  const ApiMuxAction_CloseLink({required this.link, required this.effect, required this.code, required this.reason}): super._();
  

 final  BigInt link;
 final  BigInt effect;
 final  int code;
 final  String reason;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_CloseLinkCopyWith<ApiMuxAction_CloseLink> get copyWith => _$ApiMuxAction_CloseLinkCopyWithImpl<ApiMuxAction_CloseLink>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_CloseLink&&(identical(other.link, link) || other.link == link)&&(identical(other.effect, effect) || other.effect == effect)&&(identical(other.code, code) || other.code == code)&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,effect,code,reason);
}

@override
String toString() {
    return 'ApiMuxAction.closeLink(link: $link, effect: $effect, code: $code, reason: $reason)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_CloseLinkCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_CloseLinkCopyWith(ApiMuxAction_CloseLink value, $Res Function(ApiMuxAction_CloseLink) _then) = _$ApiMuxAction_CloseLinkCopyWithImpl;
@useResult
$Res call({
 BigInt link, BigInt effect, int code, String reason
});




}
/// @nodoc
class _$ApiMuxAction_CloseLinkCopyWithImpl<$Res>
    implements $ApiMuxAction_CloseLinkCopyWith<$Res> {
  _$ApiMuxAction_CloseLinkCopyWithImpl(this._self, this._then);

  final ApiMuxAction_CloseLink _self;
  final $Res Function(ApiMuxAction_CloseLink) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? effect = null,Object? code = null,Object? reason = null,}) {
  return _then(ApiMuxAction_CloseLink(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,code: null == code ? _self.code : code // ignore: cast_nullable_to_non_nullable
as int,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ApiMuxAction_OpenStream extends ApiMuxAction {
  const ApiMuxAction_OpenStream({required this.link, required this.stream, required this.endpoint, required this.payload, required this.effect}): super._();
  

 final  BigInt link;
 final  String stream;
 final  String endpoint;
 final  BigInt payload;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_OpenStreamCopyWith<ApiMuxAction_OpenStream> get copyWith => _$ApiMuxAction_OpenStreamCopyWithImpl<ApiMuxAction_OpenStream>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_OpenStream&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.endpoint, endpoint) || other.endpoint == endpoint)&&(identical(other.payload, payload) || other.payload == payload)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,stream,endpoint,payload,effect);
}

@override
String toString() {
    return 'ApiMuxAction.openStream(link: $link, stream: $stream, endpoint: $endpoint, payload: $payload, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_OpenStreamCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_OpenStreamCopyWith(ApiMuxAction_OpenStream value, $Res Function(ApiMuxAction_OpenStream) _then) = _$ApiMuxAction_OpenStreamCopyWithImpl;
@useResult
$Res call({
 BigInt link, String stream, String endpoint, BigInt payload, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_OpenStreamCopyWithImpl<$Res>
    implements $ApiMuxAction_OpenStreamCopyWith<$Res> {
  _$ApiMuxAction_OpenStreamCopyWithImpl(this._self, this._then);

  final ApiMuxAction_OpenStream _self;
  final $Res Function(ApiMuxAction_OpenStream) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? stream = null,Object? endpoint = null,Object? payload = null,Object? effect = null,}) {
  return _then(ApiMuxAction_OpenStream(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,endpoint: null == endpoint ? _self.endpoint : endpoint // ignore: cast_nullable_to_non_nullable
as String,payload: null == payload ? _self.payload : payload // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_SendItem extends ApiMuxAction {
  const ApiMuxAction_SendItem({required this.link, required this.stream, required this.value, required this.effect}): super._();
  

 final  BigInt link;
 final  String stream;
 final  BigInt value;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_SendItemCopyWith<ApiMuxAction_SendItem> get copyWith => _$ApiMuxAction_SendItemCopyWithImpl<ApiMuxAction_SendItem>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_SendItem&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.value, value) || other.value == value)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,stream,value,effect);
}

@override
String toString() {
    return 'ApiMuxAction.sendItem(link: $link, stream: $stream, value: $value, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_SendItemCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_SendItemCopyWith(ApiMuxAction_SendItem value, $Res Function(ApiMuxAction_SendItem) _then) = _$ApiMuxAction_SendItemCopyWithImpl;
@useResult
$Res call({
 BigInt link, String stream, BigInt value, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_SendItemCopyWithImpl<$Res>
    implements $ApiMuxAction_SendItemCopyWith<$Res> {
  _$ApiMuxAction_SendItemCopyWithImpl(this._self, this._then);

  final ApiMuxAction_SendItem _self;
  final $Res Function(ApiMuxAction_SendItem) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? stream = null,Object? value = null,Object? effect = null,}) {
  return _then(ApiMuxAction_SendItem(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_EndUplink extends ApiMuxAction {
  const ApiMuxAction_EndUplink({required this.link, required this.stream, required this.effect}): super._();
  

 final  BigInt link;
 final  String stream;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_EndUplinkCopyWith<ApiMuxAction_EndUplink> get copyWith => _$ApiMuxAction_EndUplinkCopyWithImpl<ApiMuxAction_EndUplink>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_EndUplink&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,stream,effect);
}

@override
String toString() {
    return 'ApiMuxAction.endUplink(link: $link, stream: $stream, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_EndUplinkCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_EndUplinkCopyWith(ApiMuxAction_EndUplink value, $Res Function(ApiMuxAction_EndUplink) _then) = _$ApiMuxAction_EndUplinkCopyWithImpl;
@useResult
$Res call({
 BigInt link, String stream, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_EndUplinkCopyWithImpl<$Res>
    implements $ApiMuxAction_EndUplinkCopyWith<$Res> {
  _$ApiMuxAction_EndUplinkCopyWithImpl(this._self, this._then);

  final ApiMuxAction_EndUplink _self;
  final $Res Function(ApiMuxAction_EndUplink) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? stream = null,Object? effect = null,}) {
  return _then(ApiMuxAction_EndUplink(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_CancelStream extends ApiMuxAction {
  const ApiMuxAction_CancelStream({required this.link, required this.stream, required this.effect}): super._();
  

 final  BigInt link;
 final  String stream;
 final  BigInt effect;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_CancelStreamCopyWith<ApiMuxAction_CancelStream> get copyWith => _$ApiMuxAction_CancelStreamCopyWithImpl<ApiMuxAction_CancelStream>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_CancelStream&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.effect, effect) || other.effect == effect));
}


@override
int get hashCode {
    return Object.hash(runtimeType,link,stream,effect);
}

@override
String toString() {
    return 'ApiMuxAction.cancelStream(link: $link, stream: $stream, effect: $effect)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_CancelStreamCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_CancelStreamCopyWith(ApiMuxAction_CancelStream value, $Res Function(ApiMuxAction_CancelStream) _then) = _$ApiMuxAction_CancelStreamCopyWithImpl;
@useResult
$Res call({
 BigInt link, String stream, BigInt effect
});




}
/// @nodoc
class _$ApiMuxAction_CancelStreamCopyWithImpl<$Res>
    implements $ApiMuxAction_CancelStreamCopyWith<$Res> {
  _$ApiMuxAction_CancelStreamCopyWithImpl(this._self, this._then);

  final ApiMuxAction_CancelStream _self;
  final $Res Function(ApiMuxAction_CancelStream) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? link = null,Object? stream = null,Object? effect = null,}) {
  return _then(ApiMuxAction_CancelStream(
link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_DeliverItem extends ApiMuxAction {
  const ApiMuxAction_DeliverItem({required this.stream, required this.value}): super._();
  

 final  String stream;
 final  ApiMuxPayload value;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_DeliverItemCopyWith<ApiMuxAction_DeliverItem> get copyWith => _$ApiMuxAction_DeliverItemCopyWithImpl<ApiMuxAction_DeliverItem>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_DeliverItem&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.value, value) || other.value == value));
}


@override
int get hashCode {
    return Object.hash(runtimeType,stream,value);
}

@override
String toString() {
    return 'ApiMuxAction.deliverItem(stream: $stream, value: $value)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_DeliverItemCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_DeliverItemCopyWith(ApiMuxAction_DeliverItem value, $Res Function(ApiMuxAction_DeliverItem) _then) = _$ApiMuxAction_DeliverItemCopyWithImpl;
@useResult
$Res call({
 String stream, ApiMuxPayload value
});


$ApiMuxPayloadCopyWith<$Res> get value;

}
/// @nodoc
class _$ApiMuxAction_DeliverItemCopyWithImpl<$Res>
    implements $ApiMuxAction_DeliverItemCopyWith<$Res> {
  _$ApiMuxAction_DeliverItemCopyWithImpl(this._self, this._then);

  final ApiMuxAction_DeliverItem _self;
  final $Res Function(ApiMuxAction_DeliverItem) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? stream = null,Object? value = null,}) {
  return _then(ApiMuxAction_DeliverItem(
stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as ApiMuxPayload,
  ));
}

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ApiMuxPayloadCopyWith<$Res> get value {
  
  return $ApiMuxPayloadCopyWith<$Res>(_self.value, (value) {
    return _then(_self.copyWith(value: value));
  });
}
}

/// @nodoc


class ApiMuxAction_FinishStream extends ApiMuxAction {
  const ApiMuxAction_FinishStream(this.field0): super._();
  

 final  String field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_FinishStreamCopyWith<ApiMuxAction_FinishStream> get copyWith => _$ApiMuxAction_FinishStreamCopyWithImpl<ApiMuxAction_FinishStream>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_FinishStream&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.finishStream(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_FinishStreamCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_FinishStreamCopyWith(ApiMuxAction_FinishStream value, $Res Function(ApiMuxAction_FinishStream) _then) = _$ApiMuxAction_FinishStreamCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$ApiMuxAction_FinishStreamCopyWithImpl<$Res>
    implements $ApiMuxAction_FinishStreamCopyWith<$Res> {
  _$ApiMuxAction_FinishStreamCopyWithImpl(this._self, this._then);

  final ApiMuxAction_FinishStream _self;
  final $Res Function(ApiMuxAction_FinishStream) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_FinishStream(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ApiMuxAction_FailStream extends ApiMuxAction {
  const ApiMuxAction_FailStream({required this.stream, required this.error}): super._();
  

 final  String stream;
 final  ApiMuxError error;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_FailStreamCopyWith<ApiMuxAction_FailStream> get copyWith => _$ApiMuxAction_FailStreamCopyWithImpl<ApiMuxAction_FailStream>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_FailStream&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode {
    return Object.hash(runtimeType,stream,error);
}

@override
String toString() {
    return 'ApiMuxAction.failStream(stream: $stream, error: $error)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_FailStreamCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_FailStreamCopyWith(ApiMuxAction_FailStream value, $Res Function(ApiMuxAction_FailStream) _then) = _$ApiMuxAction_FailStreamCopyWithImpl;
@useResult
$Res call({
 String stream, ApiMuxError error
});




}
/// @nodoc
class _$ApiMuxAction_FailStreamCopyWithImpl<$Res>
    implements $ApiMuxAction_FailStreamCopyWith<$Res> {
  _$ApiMuxAction_FailStreamCopyWithImpl(this._self, this._then);

  final ApiMuxAction_FailStream _self;
  final $Res Function(ApiMuxAction_FailStream) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? stream = null,Object? error = null,}) {
  return _then(ApiMuxAction_FailStream(
stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as ApiMuxError,
  ));
}


}

/// @nodoc


class ApiMuxAction_SampleJitter extends ApiMuxAction {
  const ApiMuxAction_SampleJitter(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_SampleJitterCopyWith<ApiMuxAction_SampleJitter> get copyWith => _$ApiMuxAction_SampleJitterCopyWithImpl<ApiMuxAction_SampleJitter>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_SampleJitter&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.sampleJitter(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_SampleJitterCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_SampleJitterCopyWith(ApiMuxAction_SampleJitter value, $Res Function(ApiMuxAction_SampleJitter) _then) = _$ApiMuxAction_SampleJitterCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$ApiMuxAction_SampleJitterCopyWithImpl<$Res>
    implements $ApiMuxAction_SampleJitterCopyWith<$Res> {
  _$ApiMuxAction_SampleJitterCopyWithImpl(this._self, this._then);

  final ApiMuxAction_SampleJitter _self;
  final $Res Function(ApiMuxAction_SampleJitter) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_SampleJitter(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_ArmTimer extends ApiMuxAction {
  const ApiMuxAction_ArmTimer({required this.timer, required this.deadlineMicros, required this.purpose}): super._();
  

 final  BigInt timer;
 final  BigInt deadlineMicros;
 final  ApiMuxTimerPurpose purpose;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_ArmTimerCopyWith<ApiMuxAction_ArmTimer> get copyWith => _$ApiMuxAction_ArmTimerCopyWithImpl<ApiMuxAction_ArmTimer>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_ArmTimer&&(identical(other.timer, timer) || other.timer == timer)&&(identical(other.deadlineMicros, deadlineMicros) || other.deadlineMicros == deadlineMicros)&&(identical(other.purpose, purpose) || other.purpose == purpose));
}


@override
int get hashCode {
    return Object.hash(runtimeType,timer,deadlineMicros,purpose);
}

@override
String toString() {
    return 'ApiMuxAction.armTimer(timer: $timer, deadlineMicros: $deadlineMicros, purpose: $purpose)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_ArmTimerCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_ArmTimerCopyWith(ApiMuxAction_ArmTimer value, $Res Function(ApiMuxAction_ArmTimer) _then) = _$ApiMuxAction_ArmTimerCopyWithImpl;
@useResult
$Res call({
 BigInt timer, BigInt deadlineMicros, ApiMuxTimerPurpose purpose
});




}
/// @nodoc
class _$ApiMuxAction_ArmTimerCopyWithImpl<$Res>
    implements $ApiMuxAction_ArmTimerCopyWith<$Res> {
  _$ApiMuxAction_ArmTimerCopyWithImpl(this._self, this._then);

  final ApiMuxAction_ArmTimer _self;
  final $Res Function(ApiMuxAction_ArmTimer) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? timer = null,Object? deadlineMicros = null,Object? purpose = null,}) {
  return _then(ApiMuxAction_ArmTimer(
timer: null == timer ? _self.timer : timer // ignore: cast_nullable_to_non_nullable
as BigInt,deadlineMicros: null == deadlineMicros ? _self.deadlineMicros : deadlineMicros // ignore: cast_nullable_to_non_nullable
as BigInt,purpose: null == purpose ? _self.purpose : purpose // ignore: cast_nullable_to_non_nullable
as ApiMuxTimerPurpose,
  ));
}


}

/// @nodoc


class ApiMuxAction_CancelTimer extends ApiMuxAction {
  const ApiMuxAction_CancelTimer(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_CancelTimerCopyWith<ApiMuxAction_CancelTimer> get copyWith => _$ApiMuxAction_CancelTimerCopyWithImpl<ApiMuxAction_CancelTimer>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_CancelTimer&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxAction.cancelTimer(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_CancelTimerCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_CancelTimerCopyWith(ApiMuxAction_CancelTimer value, $Res Function(ApiMuxAction_CancelTimer) _then) = _$ApiMuxAction_CancelTimerCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$ApiMuxAction_CancelTimerCopyWithImpl<$Res>
    implements $ApiMuxAction_CancelTimerCopyWith<$Res> {
  _$ApiMuxAction_CancelTimerCopyWithImpl(this._self, this._then);

  final ApiMuxAction_CancelTimer _self;
  final $Res Function(ApiMuxAction_CancelTimer) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_CancelTimer(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_PublishGeneration extends ApiMuxAction {
  const ApiMuxAction_PublishGeneration({required this.info, required this.ticket}): super._();
  

 final  ApiMuxGenerationInfo info;
 final  BigInt ticket;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_PublishGenerationCopyWith<ApiMuxAction_PublishGeneration> get copyWith => _$ApiMuxAction_PublishGenerationCopyWithImpl<ApiMuxAction_PublishGeneration>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_PublishGeneration&&(identical(other.info, info) || other.info == info)&&(identical(other.ticket, ticket) || other.ticket == ticket));
}


@override
int get hashCode {
    return Object.hash(runtimeType,info,ticket);
}

@override
String toString() {
    return 'ApiMuxAction.publishGeneration(info: $info, ticket: $ticket)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_PublishGenerationCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_PublishGenerationCopyWith(ApiMuxAction_PublishGeneration value, $Res Function(ApiMuxAction_PublishGeneration) _then) = _$ApiMuxAction_PublishGenerationCopyWithImpl;
@useResult
$Res call({
 ApiMuxGenerationInfo info, BigInt ticket
});




}
/// @nodoc
class _$ApiMuxAction_PublishGenerationCopyWithImpl<$Res>
    implements $ApiMuxAction_PublishGenerationCopyWith<$Res> {
  _$ApiMuxAction_PublishGenerationCopyWithImpl(this._self, this._then);

  final ApiMuxAction_PublishGeneration _self;
  final $Res Function(ApiMuxAction_PublishGeneration) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? info = null,Object? ticket = null,}) {
  return _then(ApiMuxAction_PublishGeneration(
info: null == info ? _self.info : info // ignore: cast_nullable_to_non_nullable
as ApiMuxGenerationInfo,ticket: null == ticket ? _self.ticket : ticket // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_PublishHostEvent extends ApiMuxAction {
  const ApiMuxAction_PublishHostEvent({required this.event, this.generation, required this.ticket}): super._();
  

 final  BigInt event;
 final  BigInt? generation;
 final  BigInt ticket;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_PublishHostEventCopyWith<ApiMuxAction_PublishHostEvent> get copyWith => _$ApiMuxAction_PublishHostEventCopyWithImpl<ApiMuxAction_PublishHostEvent>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_PublishHostEvent&&(identical(other.event, event) || other.event == event)&&(identical(other.generation, generation) || other.generation == generation)&&(identical(other.ticket, ticket) || other.ticket == ticket));
}


@override
int get hashCode {
    return Object.hash(runtimeType,event,generation,ticket);
}

@override
String toString() {
    return 'ApiMuxAction.publishHostEvent(event: $event, generation: $generation, ticket: $ticket)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_PublishHostEventCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_PublishHostEventCopyWith(ApiMuxAction_PublishHostEvent value, $Res Function(ApiMuxAction_PublishHostEvent) _then) = _$ApiMuxAction_PublishHostEventCopyWithImpl;
@useResult
$Res call({
 BigInt event, BigInt? generation, BigInt ticket
});




}
/// @nodoc
class _$ApiMuxAction_PublishHostEventCopyWithImpl<$Res>
    implements $ApiMuxAction_PublishHostEventCopyWith<$Res> {
  _$ApiMuxAction_PublishHostEventCopyWithImpl(this._self, this._then);

  final ApiMuxAction_PublishHostEvent _self;
  final $Res Function(ApiMuxAction_PublishHostEvent) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? event = null,Object? generation = freezed,Object? ticket = null,}) {
  return _then(ApiMuxAction_PublishHostEvent(
event: null == event ? _self.event : event // ignore: cast_nullable_to_non_nullable
as BigInt,generation: freezed == generation ? _self.generation : generation // ignore: cast_nullable_to_non_nullable
as BigInt?,ticket: null == ticket ? _self.ticket : ticket // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxAction_ReleaseObjects extends ApiMuxAction {
  const ApiMuxAction_ReleaseObjects(this.field0): super._();
  

 final  Uint64List field0;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxAction_ReleaseObjectsCopyWith<ApiMuxAction_ReleaseObjects> get copyWith => _$ApiMuxAction_ReleaseObjectsCopyWithImpl<ApiMuxAction_ReleaseObjects>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxAction_ReleaseObjects&&const DeepCollectionEquality().equals(other.field0, field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(field0));
}

@override
String toString() {
    return 'ApiMuxAction.releaseObjects(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxAction_ReleaseObjectsCopyWith<$Res> implements $ApiMuxActionCopyWith<$Res> {
  factory $ApiMuxAction_ReleaseObjectsCopyWith(ApiMuxAction_ReleaseObjects value, $Res Function(ApiMuxAction_ReleaseObjects) _then) = _$ApiMuxAction_ReleaseObjectsCopyWithImpl;
@useResult
$Res call({
 Uint64List field0
});




}
/// @nodoc
class _$ApiMuxAction_ReleaseObjectsCopyWithImpl<$Res>
    implements $ApiMuxAction_ReleaseObjectsCopyWith<$Res> {
  _$ApiMuxAction_ReleaseObjectsCopyWithImpl(this._self, this._then);

  final ApiMuxAction_ReleaseObjects _self;
  final $Res Function(ApiMuxAction_ReleaseObjects) _then;

/// Create a copy of ApiMuxAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxAction_ReleaseObjects(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as Uint64List,
  ));
}


}

/// @nodoc
mixin _$ApiMuxFrame {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxFrame);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ApiMuxFrame()';
}


}

/// @nodoc
class $ApiMuxFrameCopyWith<$Res>  {
$ApiMuxFrameCopyWith(ApiMuxFrame _, $Res Function(ApiMuxFrame) __);
}


/// Adds pattern-matching-related methods to [ApiMuxFrame].
extension ApiMuxFramePatterns on ApiMuxFrame {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ApiMuxFrame_Item value)?  item,TResult Function( ApiMuxFrame_End value)?  end,TResult Function( ApiMuxFrame_Error value)?  error,TResult Function( ApiMuxFrame_Host value)?  host,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ApiMuxFrame_Item() when item != null:
return item(_that);case ApiMuxFrame_End() when end != null:
return end(_that);case ApiMuxFrame_Error() when error != null:
return error(_that);case ApiMuxFrame_Host() when host != null:
return host(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ApiMuxFrame_Item value)  item,required TResult Function( ApiMuxFrame_End value)  end,required TResult Function( ApiMuxFrame_Error value)  error,required TResult Function( ApiMuxFrame_Host value)  host,}){
final _that = this;
switch (_that) {
case ApiMuxFrame_Item():
return item(_that);case ApiMuxFrame_End():
return end(_that);case ApiMuxFrame_Error():
return error(_that);case ApiMuxFrame_Host():
return host(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ApiMuxFrame_Item value)?  item,TResult? Function( ApiMuxFrame_End value)?  end,TResult? Function( ApiMuxFrame_Error value)?  error,TResult? Function( ApiMuxFrame_Host value)?  host,}){
final _that = this;
switch (_that) {
case ApiMuxFrame_Item() when item != null:
return item(_that);case ApiMuxFrame_End() when end != null:
return end(_that);case ApiMuxFrame_Error() when error != null:
return error(_that);case ApiMuxFrame_Host() when host != null:
return host(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( ApiMuxPayload field0)?  item,TResult Function()?  end,TResult Function( ApiMuxError field0)?  error,TResult Function( ApiMuxHostEvent field0)?  host,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ApiMuxFrame_Item() when item != null:
return item(_that.field0);case ApiMuxFrame_End() when end != null:
return end();case ApiMuxFrame_Error() when error != null:
return error(_that.field0);case ApiMuxFrame_Host() when host != null:
return host(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( ApiMuxPayload field0)  item,required TResult Function()  end,required TResult Function( ApiMuxError field0)  error,required TResult Function( ApiMuxHostEvent field0)  host,}) {final _that = this;
switch (_that) {
case ApiMuxFrame_Item():
return item(_that.field0);case ApiMuxFrame_End():
return end();case ApiMuxFrame_Error():
return error(_that.field0);case ApiMuxFrame_Host():
return host(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( ApiMuxPayload field0)?  item,TResult? Function()?  end,TResult? Function( ApiMuxError field0)?  error,TResult? Function( ApiMuxHostEvent field0)?  host,}) {final _that = this;
switch (_that) {
case ApiMuxFrame_Item() when item != null:
return item(_that.field0);case ApiMuxFrame_End() when end != null:
return end();case ApiMuxFrame_Error() when error != null:
return error(_that.field0);case ApiMuxFrame_Host() when host != null:
return host(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class ApiMuxFrame_Item extends ApiMuxFrame {
  const ApiMuxFrame_Item(this.field0): super._();
  

 final  ApiMuxPayload field0;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxFrame_ItemCopyWith<ApiMuxFrame_Item> get copyWith => _$ApiMuxFrame_ItemCopyWithImpl<ApiMuxFrame_Item>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxFrame_Item&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxFrame.item(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxFrame_ItemCopyWith<$Res> implements $ApiMuxFrameCopyWith<$Res> {
  factory $ApiMuxFrame_ItemCopyWith(ApiMuxFrame_Item value, $Res Function(ApiMuxFrame_Item) _then) = _$ApiMuxFrame_ItemCopyWithImpl;
@useResult
$Res call({
 ApiMuxPayload field0
});


$ApiMuxPayloadCopyWith<$Res> get field0;

}
/// @nodoc
class _$ApiMuxFrame_ItemCopyWithImpl<$Res>
    implements $ApiMuxFrame_ItemCopyWith<$Res> {
  _$ApiMuxFrame_ItemCopyWithImpl(this._self, this._then);

  final ApiMuxFrame_Item _self;
  final $Res Function(ApiMuxFrame_Item) _then;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxFrame_Item(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as ApiMuxPayload,
  ));
}

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ApiMuxPayloadCopyWith<$Res> get field0 {
  
  return $ApiMuxPayloadCopyWith<$Res>(_self.field0, (value) {
    return _then(_self.copyWith(field0: value));
  });
}
}

/// @nodoc


class ApiMuxFrame_End extends ApiMuxFrame {
  const ApiMuxFrame_End(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxFrame_End);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ApiMuxFrame.end()';
}


}




/// @nodoc


class ApiMuxFrame_Error extends ApiMuxFrame {
  const ApiMuxFrame_Error(this.field0): super._();
  

 final  ApiMuxError field0;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxFrame_ErrorCopyWith<ApiMuxFrame_Error> get copyWith => _$ApiMuxFrame_ErrorCopyWithImpl<ApiMuxFrame_Error>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxFrame_Error&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxFrame.error(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxFrame_ErrorCopyWith<$Res> implements $ApiMuxFrameCopyWith<$Res> {
  factory $ApiMuxFrame_ErrorCopyWith(ApiMuxFrame_Error value, $Res Function(ApiMuxFrame_Error) _then) = _$ApiMuxFrame_ErrorCopyWithImpl;
@useResult
$Res call({
 ApiMuxError field0
});




}
/// @nodoc
class _$ApiMuxFrame_ErrorCopyWithImpl<$Res>
    implements $ApiMuxFrame_ErrorCopyWith<$Res> {
  _$ApiMuxFrame_ErrorCopyWithImpl(this._self, this._then);

  final ApiMuxFrame_Error _self;
  final $Res Function(ApiMuxFrame_Error) _then;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxFrame_Error(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as ApiMuxError,
  ));
}


}

/// @nodoc


class ApiMuxFrame_Host extends ApiMuxFrame {
  const ApiMuxFrame_Host(this.field0): super._();
  

 final  ApiMuxHostEvent field0;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxFrame_HostCopyWith<ApiMuxFrame_Host> get copyWith => _$ApiMuxFrame_HostCopyWithImpl<ApiMuxFrame_Host>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxFrame_Host&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxFrame.host(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxFrame_HostCopyWith<$Res> implements $ApiMuxFrameCopyWith<$Res> {
  factory $ApiMuxFrame_HostCopyWith(ApiMuxFrame_Host value, $Res Function(ApiMuxFrame_Host) _then) = _$ApiMuxFrame_HostCopyWithImpl;
@useResult
$Res call({
 ApiMuxHostEvent field0
});




}
/// @nodoc
class _$ApiMuxFrame_HostCopyWithImpl<$Res>
    implements $ApiMuxFrame_HostCopyWith<$Res> {
  _$ApiMuxFrame_HostCopyWithImpl(this._self, this._then);

  final ApiMuxFrame_Host _self;
  final $Res Function(ApiMuxFrame_Host) _then;

/// Create a copy of ApiMuxFrame
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxFrame_Host(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as ApiMuxHostEvent,
  ));
}


}

/// @nodoc
mixin _$ApiMuxInput {

 BigInt get nowMicros;
/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInputCopyWith<ApiMuxInput> get copyWith => _$ApiMuxInputCopyWithImpl<ApiMuxInput>(this as ApiMuxInput, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as ApiMuxInput;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput&&(identical(other.nowMicros, _this.nowMicros) || other.nowMicros == _this.nowMicros));
}


@override
int get hashCode {
  final _this = this as ApiMuxInput;
  return Object.hash(runtimeType,_this.nowMicros);
}

@override
String toString() {
  final _this = this as ApiMuxInput;
  return 'ApiMuxInput(nowMicros: ${_this.nowMicros})';
}


}

/// @nodoc
abstract mixin class $ApiMuxInputCopyWith<$Res>  {
  factory $ApiMuxInputCopyWith(ApiMuxInput value, $Res Function(ApiMuxInput) _then) = _$ApiMuxInputCopyWithImpl;
@useResult
$Res call({
 BigInt nowMicros
});




}
/// @nodoc
class _$ApiMuxInputCopyWithImpl<$Res>
    implements $ApiMuxInputCopyWith<$Res> {
  _$ApiMuxInputCopyWithImpl(this._self, this._then);

  final ApiMuxInput _self;
  final $Res Function(ApiMuxInput) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? nowMicros = null,}) {
  return _then(_self.copyWith(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}

}


/// Adds pattern-matching-related methods to [ApiMuxInput].
extension ApiMuxInputPatterns on ApiMuxInput {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ApiMuxInput_ReadyRequested value)?  readyRequested,TResult Function( ApiMuxInput_WaiterTimedOut value)?  waiterTimedOut,TResult Function( ApiMuxInput_ReconnectRequested value)?  reconnectRequested,TResult Function( ApiMuxInput_CloseRequested value)?  closeRequested,TResult Function( ApiMuxInput_OpenStreamRequested value)?  openStreamRequested,TResult Function( ApiMuxInput_SendItemRequested value)?  sendItemRequested,TResult Function( ApiMuxInput_EndUplinkRequested value)?  endUplinkRequested,TResult Function( ApiMuxInput_CancelStreamRequested value)?  cancelStreamRequested,TResult Function( ApiMuxInput_LinkOpened value)?  linkOpened,TResult Function( ApiMuxInput_LinkOpenFailed value)?  linkOpenFailed,TResult Function( ApiMuxInput_LinkStarted value)?  linkStarted,TResult Function( ApiMuxInput_FrameReceived value)?  frameReceived,TResult Function( ApiMuxInput_LinkLost value)?  linkLost,TResult Function( ApiMuxInput_TimerFired value)?  timerFired,TResult Function( ApiMuxInput_JitterSampled value)?  jitterSampled,TResult Function( ApiMuxInput_IoOutcome value)?  ioOutcome,TResult Function( ApiMuxInput_ResolvePendingRequest value)?  resolvePendingRequest,TResult Function( ApiMuxInput_ClaimAction value)?  claimAction,TResult Function( ApiMuxInput_ActionDone value)?  actionDone,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested() when readyRequested != null:
return readyRequested(_that);case ApiMuxInput_WaiterTimedOut() when waiterTimedOut != null:
return waiterTimedOut(_that);case ApiMuxInput_ReconnectRequested() when reconnectRequested != null:
return reconnectRequested(_that);case ApiMuxInput_CloseRequested() when closeRequested != null:
return closeRequested(_that);case ApiMuxInput_OpenStreamRequested() when openStreamRequested != null:
return openStreamRequested(_that);case ApiMuxInput_SendItemRequested() when sendItemRequested != null:
return sendItemRequested(_that);case ApiMuxInput_EndUplinkRequested() when endUplinkRequested != null:
return endUplinkRequested(_that);case ApiMuxInput_CancelStreamRequested() when cancelStreamRequested != null:
return cancelStreamRequested(_that);case ApiMuxInput_LinkOpened() when linkOpened != null:
return linkOpened(_that);case ApiMuxInput_LinkOpenFailed() when linkOpenFailed != null:
return linkOpenFailed(_that);case ApiMuxInput_LinkStarted() when linkStarted != null:
return linkStarted(_that);case ApiMuxInput_FrameReceived() when frameReceived != null:
return frameReceived(_that);case ApiMuxInput_LinkLost() when linkLost != null:
return linkLost(_that);case ApiMuxInput_TimerFired() when timerFired != null:
return timerFired(_that);case ApiMuxInput_JitterSampled() when jitterSampled != null:
return jitterSampled(_that);case ApiMuxInput_IoOutcome() when ioOutcome != null:
return ioOutcome(_that);case ApiMuxInput_ResolvePendingRequest() when resolvePendingRequest != null:
return resolvePendingRequest(_that);case ApiMuxInput_ClaimAction() when claimAction != null:
return claimAction(_that);case ApiMuxInput_ActionDone() when actionDone != null:
return actionDone(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ApiMuxInput_ReadyRequested value)  readyRequested,required TResult Function( ApiMuxInput_WaiterTimedOut value)  waiterTimedOut,required TResult Function( ApiMuxInput_ReconnectRequested value)  reconnectRequested,required TResult Function( ApiMuxInput_CloseRequested value)  closeRequested,required TResult Function( ApiMuxInput_OpenStreamRequested value)  openStreamRequested,required TResult Function( ApiMuxInput_SendItemRequested value)  sendItemRequested,required TResult Function( ApiMuxInput_EndUplinkRequested value)  endUplinkRequested,required TResult Function( ApiMuxInput_CancelStreamRequested value)  cancelStreamRequested,required TResult Function( ApiMuxInput_LinkOpened value)  linkOpened,required TResult Function( ApiMuxInput_LinkOpenFailed value)  linkOpenFailed,required TResult Function( ApiMuxInput_LinkStarted value)  linkStarted,required TResult Function( ApiMuxInput_FrameReceived value)  frameReceived,required TResult Function( ApiMuxInput_LinkLost value)  linkLost,required TResult Function( ApiMuxInput_TimerFired value)  timerFired,required TResult Function( ApiMuxInput_JitterSampled value)  jitterSampled,required TResult Function( ApiMuxInput_IoOutcome value)  ioOutcome,required TResult Function( ApiMuxInput_ResolvePendingRequest value)  resolvePendingRequest,required TResult Function( ApiMuxInput_ClaimAction value)  claimAction,required TResult Function( ApiMuxInput_ActionDone value)  actionDone,}){
final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested():
return readyRequested(_that);case ApiMuxInput_WaiterTimedOut():
return waiterTimedOut(_that);case ApiMuxInput_ReconnectRequested():
return reconnectRequested(_that);case ApiMuxInput_CloseRequested():
return closeRequested(_that);case ApiMuxInput_OpenStreamRequested():
return openStreamRequested(_that);case ApiMuxInput_SendItemRequested():
return sendItemRequested(_that);case ApiMuxInput_EndUplinkRequested():
return endUplinkRequested(_that);case ApiMuxInput_CancelStreamRequested():
return cancelStreamRequested(_that);case ApiMuxInput_LinkOpened():
return linkOpened(_that);case ApiMuxInput_LinkOpenFailed():
return linkOpenFailed(_that);case ApiMuxInput_LinkStarted():
return linkStarted(_that);case ApiMuxInput_FrameReceived():
return frameReceived(_that);case ApiMuxInput_LinkLost():
return linkLost(_that);case ApiMuxInput_TimerFired():
return timerFired(_that);case ApiMuxInput_JitterSampled():
return jitterSampled(_that);case ApiMuxInput_IoOutcome():
return ioOutcome(_that);case ApiMuxInput_ResolvePendingRequest():
return resolvePendingRequest(_that);case ApiMuxInput_ClaimAction():
return claimAction(_that);case ApiMuxInput_ActionDone():
return actionDone(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ApiMuxInput_ReadyRequested value)?  readyRequested,TResult? Function( ApiMuxInput_WaiterTimedOut value)?  waiterTimedOut,TResult? Function( ApiMuxInput_ReconnectRequested value)?  reconnectRequested,TResult? Function( ApiMuxInput_CloseRequested value)?  closeRequested,TResult? Function( ApiMuxInput_OpenStreamRequested value)?  openStreamRequested,TResult? Function( ApiMuxInput_SendItemRequested value)?  sendItemRequested,TResult? Function( ApiMuxInput_EndUplinkRequested value)?  endUplinkRequested,TResult? Function( ApiMuxInput_CancelStreamRequested value)?  cancelStreamRequested,TResult? Function( ApiMuxInput_LinkOpened value)?  linkOpened,TResult? Function( ApiMuxInput_LinkOpenFailed value)?  linkOpenFailed,TResult? Function( ApiMuxInput_LinkStarted value)?  linkStarted,TResult? Function( ApiMuxInput_FrameReceived value)?  frameReceived,TResult? Function( ApiMuxInput_LinkLost value)?  linkLost,TResult? Function( ApiMuxInput_TimerFired value)?  timerFired,TResult? Function( ApiMuxInput_JitterSampled value)?  jitterSampled,TResult? Function( ApiMuxInput_IoOutcome value)?  ioOutcome,TResult? Function( ApiMuxInput_ResolvePendingRequest value)?  resolvePendingRequest,TResult? Function( ApiMuxInput_ClaimAction value)?  claimAction,TResult? Function( ApiMuxInput_ActionDone value)?  actionDone,}){
final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested() when readyRequested != null:
return readyRequested(_that);case ApiMuxInput_WaiterTimedOut() when waiterTimedOut != null:
return waiterTimedOut(_that);case ApiMuxInput_ReconnectRequested() when reconnectRequested != null:
return reconnectRequested(_that);case ApiMuxInput_CloseRequested() when closeRequested != null:
return closeRequested(_that);case ApiMuxInput_OpenStreamRequested() when openStreamRequested != null:
return openStreamRequested(_that);case ApiMuxInput_SendItemRequested() when sendItemRequested != null:
return sendItemRequested(_that);case ApiMuxInput_EndUplinkRequested() when endUplinkRequested != null:
return endUplinkRequested(_that);case ApiMuxInput_CancelStreamRequested() when cancelStreamRequested != null:
return cancelStreamRequested(_that);case ApiMuxInput_LinkOpened() when linkOpened != null:
return linkOpened(_that);case ApiMuxInput_LinkOpenFailed() when linkOpenFailed != null:
return linkOpenFailed(_that);case ApiMuxInput_LinkStarted() when linkStarted != null:
return linkStarted(_that);case ApiMuxInput_FrameReceived() when frameReceived != null:
return frameReceived(_that);case ApiMuxInput_LinkLost() when linkLost != null:
return linkLost(_that);case ApiMuxInput_TimerFired() when timerFired != null:
return timerFired(_that);case ApiMuxInput_JitterSampled() when jitterSampled != null:
return jitterSampled(_that);case ApiMuxInput_IoOutcome() when ioOutcome != null:
return ioOutcome(_that);case ApiMuxInput_ResolvePendingRequest() when resolvePendingRequest != null:
return resolvePendingRequest(_that);case ApiMuxInput_ClaimAction() when claimAction != null:
return claimAction(_that);case ApiMuxInput_ActionDone() when actionDone != null:
return actionDone(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( BigInt nowMicros,  BigInt waiter,  BigInt? timeoutMicros)?  readyRequested,TResult Function( BigInt nowMicros,  BigInt waiter)?  waiterTimedOut,TResult Function( BigInt nowMicros)?  reconnectRequested,TResult Function( BigInt nowMicros)?  closeRequested,TResult Function( BigInt nowMicros,  String stream,  String endpoint,  BigInt payload)?  openStreamRequested,TResult Function( BigInt nowMicros,  String stream,  BigInt value)?  sendItemRequested,TResult Function( BigInt nowMicros,  String stream)?  endUplinkRequested,TResult Function( BigInt nowMicros,  String stream)?  cancelStreamRequested,TResult Function( BigInt nowMicros,  BigInt attempt,  BigInt link)?  linkOpened,TResult Function( BigInt nowMicros,  BigInt attempt,  ApiMuxError failure)?  linkOpenFailed,TResult Function( BigInt nowMicros,  BigInt link,  String eventsStream)?  linkStarted,TResult Function( BigInt nowMicros,  BigInt link,  String stream,  ApiMuxFrame frame)?  frameReceived,TResult Function( BigInt nowMicros,  BigInt link,  ApiMuxError failure)?  linkLost,TResult Function( BigInt nowMicros,  BigInt timer)?  timerFired,TResult Function( BigInt nowMicros,  BigInt jitter,  double sample)?  jitterSampled,TResult Function( BigInt nowMicros,  BigInt effect,  ApiMuxIoStatus status,  ApiMuxError? failure)?  ioOutcome,TResult Function( BigInt nowMicros,  String requestId,  BigInt cancelledEvent)?  resolvePendingRequest,TResult Function( BigInt nowMicros,  BigInt ticket)?  claimAction,TResult Function( BigInt nowMicros,  BigInt ticket)?  actionDone,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested() when readyRequested != null:
return readyRequested(_that.nowMicros,_that.waiter,_that.timeoutMicros);case ApiMuxInput_WaiterTimedOut() when waiterTimedOut != null:
return waiterTimedOut(_that.nowMicros,_that.waiter);case ApiMuxInput_ReconnectRequested() when reconnectRequested != null:
return reconnectRequested(_that.nowMicros);case ApiMuxInput_CloseRequested() when closeRequested != null:
return closeRequested(_that.nowMicros);case ApiMuxInput_OpenStreamRequested() when openStreamRequested != null:
return openStreamRequested(_that.nowMicros,_that.stream,_that.endpoint,_that.payload);case ApiMuxInput_SendItemRequested() when sendItemRequested != null:
return sendItemRequested(_that.nowMicros,_that.stream,_that.value);case ApiMuxInput_EndUplinkRequested() when endUplinkRequested != null:
return endUplinkRequested(_that.nowMicros,_that.stream);case ApiMuxInput_CancelStreamRequested() when cancelStreamRequested != null:
return cancelStreamRequested(_that.nowMicros,_that.stream);case ApiMuxInput_LinkOpened() when linkOpened != null:
return linkOpened(_that.nowMicros,_that.attempt,_that.link);case ApiMuxInput_LinkOpenFailed() when linkOpenFailed != null:
return linkOpenFailed(_that.nowMicros,_that.attempt,_that.failure);case ApiMuxInput_LinkStarted() when linkStarted != null:
return linkStarted(_that.nowMicros,_that.link,_that.eventsStream);case ApiMuxInput_FrameReceived() when frameReceived != null:
return frameReceived(_that.nowMicros,_that.link,_that.stream,_that.frame);case ApiMuxInput_LinkLost() when linkLost != null:
return linkLost(_that.nowMicros,_that.link,_that.failure);case ApiMuxInput_TimerFired() when timerFired != null:
return timerFired(_that.nowMicros,_that.timer);case ApiMuxInput_JitterSampled() when jitterSampled != null:
return jitterSampled(_that.nowMicros,_that.jitter,_that.sample);case ApiMuxInput_IoOutcome() when ioOutcome != null:
return ioOutcome(_that.nowMicros,_that.effect,_that.status,_that.failure);case ApiMuxInput_ResolvePendingRequest() when resolvePendingRequest != null:
return resolvePendingRequest(_that.nowMicros,_that.requestId,_that.cancelledEvent);case ApiMuxInput_ClaimAction() when claimAction != null:
return claimAction(_that.nowMicros,_that.ticket);case ApiMuxInput_ActionDone() when actionDone != null:
return actionDone(_that.nowMicros,_that.ticket);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( BigInt nowMicros,  BigInt waiter,  BigInt? timeoutMicros)  readyRequested,required TResult Function( BigInt nowMicros,  BigInt waiter)  waiterTimedOut,required TResult Function( BigInt nowMicros)  reconnectRequested,required TResult Function( BigInt nowMicros)  closeRequested,required TResult Function( BigInt nowMicros,  String stream,  String endpoint,  BigInt payload)  openStreamRequested,required TResult Function( BigInt nowMicros,  String stream,  BigInt value)  sendItemRequested,required TResult Function( BigInt nowMicros,  String stream)  endUplinkRequested,required TResult Function( BigInt nowMicros,  String stream)  cancelStreamRequested,required TResult Function( BigInt nowMicros,  BigInt attempt,  BigInt link)  linkOpened,required TResult Function( BigInt nowMicros,  BigInt attempt,  ApiMuxError failure)  linkOpenFailed,required TResult Function( BigInt nowMicros,  BigInt link,  String eventsStream)  linkStarted,required TResult Function( BigInt nowMicros,  BigInt link,  String stream,  ApiMuxFrame frame)  frameReceived,required TResult Function( BigInt nowMicros,  BigInt link,  ApiMuxError failure)  linkLost,required TResult Function( BigInt nowMicros,  BigInt timer)  timerFired,required TResult Function( BigInt nowMicros,  BigInt jitter,  double sample)  jitterSampled,required TResult Function( BigInt nowMicros,  BigInt effect,  ApiMuxIoStatus status,  ApiMuxError? failure)  ioOutcome,required TResult Function( BigInt nowMicros,  String requestId,  BigInt cancelledEvent)  resolvePendingRequest,required TResult Function( BigInt nowMicros,  BigInt ticket)  claimAction,required TResult Function( BigInt nowMicros,  BigInt ticket)  actionDone,}) {final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested():
return readyRequested(_that.nowMicros,_that.waiter,_that.timeoutMicros);case ApiMuxInput_WaiterTimedOut():
return waiterTimedOut(_that.nowMicros,_that.waiter);case ApiMuxInput_ReconnectRequested():
return reconnectRequested(_that.nowMicros);case ApiMuxInput_CloseRequested():
return closeRequested(_that.nowMicros);case ApiMuxInput_OpenStreamRequested():
return openStreamRequested(_that.nowMicros,_that.stream,_that.endpoint,_that.payload);case ApiMuxInput_SendItemRequested():
return sendItemRequested(_that.nowMicros,_that.stream,_that.value);case ApiMuxInput_EndUplinkRequested():
return endUplinkRequested(_that.nowMicros,_that.stream);case ApiMuxInput_CancelStreamRequested():
return cancelStreamRequested(_that.nowMicros,_that.stream);case ApiMuxInput_LinkOpened():
return linkOpened(_that.nowMicros,_that.attempt,_that.link);case ApiMuxInput_LinkOpenFailed():
return linkOpenFailed(_that.nowMicros,_that.attempt,_that.failure);case ApiMuxInput_LinkStarted():
return linkStarted(_that.nowMicros,_that.link,_that.eventsStream);case ApiMuxInput_FrameReceived():
return frameReceived(_that.nowMicros,_that.link,_that.stream,_that.frame);case ApiMuxInput_LinkLost():
return linkLost(_that.nowMicros,_that.link,_that.failure);case ApiMuxInput_TimerFired():
return timerFired(_that.nowMicros,_that.timer);case ApiMuxInput_JitterSampled():
return jitterSampled(_that.nowMicros,_that.jitter,_that.sample);case ApiMuxInput_IoOutcome():
return ioOutcome(_that.nowMicros,_that.effect,_that.status,_that.failure);case ApiMuxInput_ResolvePendingRequest():
return resolvePendingRequest(_that.nowMicros,_that.requestId,_that.cancelledEvent);case ApiMuxInput_ClaimAction():
return claimAction(_that.nowMicros,_that.ticket);case ApiMuxInput_ActionDone():
return actionDone(_that.nowMicros,_that.ticket);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( BigInt nowMicros,  BigInt waiter,  BigInt? timeoutMicros)?  readyRequested,TResult? Function( BigInt nowMicros,  BigInt waiter)?  waiterTimedOut,TResult? Function( BigInt nowMicros)?  reconnectRequested,TResult? Function( BigInt nowMicros)?  closeRequested,TResult? Function( BigInt nowMicros,  String stream,  String endpoint,  BigInt payload)?  openStreamRequested,TResult? Function( BigInt nowMicros,  String stream,  BigInt value)?  sendItemRequested,TResult? Function( BigInt nowMicros,  String stream)?  endUplinkRequested,TResult? Function( BigInt nowMicros,  String stream)?  cancelStreamRequested,TResult? Function( BigInt nowMicros,  BigInt attempt,  BigInt link)?  linkOpened,TResult? Function( BigInt nowMicros,  BigInt attempt,  ApiMuxError failure)?  linkOpenFailed,TResult? Function( BigInt nowMicros,  BigInt link,  String eventsStream)?  linkStarted,TResult? Function( BigInt nowMicros,  BigInt link,  String stream,  ApiMuxFrame frame)?  frameReceived,TResult? Function( BigInt nowMicros,  BigInt link,  ApiMuxError failure)?  linkLost,TResult? Function( BigInt nowMicros,  BigInt timer)?  timerFired,TResult? Function( BigInt nowMicros,  BigInt jitter,  double sample)?  jitterSampled,TResult? Function( BigInt nowMicros,  BigInt effect,  ApiMuxIoStatus status,  ApiMuxError? failure)?  ioOutcome,TResult? Function( BigInt nowMicros,  String requestId,  BigInt cancelledEvent)?  resolvePendingRequest,TResult? Function( BigInt nowMicros,  BigInt ticket)?  claimAction,TResult? Function( BigInt nowMicros,  BigInt ticket)?  actionDone,}) {final _that = this;
switch (_that) {
case ApiMuxInput_ReadyRequested() when readyRequested != null:
return readyRequested(_that.nowMicros,_that.waiter,_that.timeoutMicros);case ApiMuxInput_WaiterTimedOut() when waiterTimedOut != null:
return waiterTimedOut(_that.nowMicros,_that.waiter);case ApiMuxInput_ReconnectRequested() when reconnectRequested != null:
return reconnectRequested(_that.nowMicros);case ApiMuxInput_CloseRequested() when closeRequested != null:
return closeRequested(_that.nowMicros);case ApiMuxInput_OpenStreamRequested() when openStreamRequested != null:
return openStreamRequested(_that.nowMicros,_that.stream,_that.endpoint,_that.payload);case ApiMuxInput_SendItemRequested() when sendItemRequested != null:
return sendItemRequested(_that.nowMicros,_that.stream,_that.value);case ApiMuxInput_EndUplinkRequested() when endUplinkRequested != null:
return endUplinkRequested(_that.nowMicros,_that.stream);case ApiMuxInput_CancelStreamRequested() when cancelStreamRequested != null:
return cancelStreamRequested(_that.nowMicros,_that.stream);case ApiMuxInput_LinkOpened() when linkOpened != null:
return linkOpened(_that.nowMicros,_that.attempt,_that.link);case ApiMuxInput_LinkOpenFailed() when linkOpenFailed != null:
return linkOpenFailed(_that.nowMicros,_that.attempt,_that.failure);case ApiMuxInput_LinkStarted() when linkStarted != null:
return linkStarted(_that.nowMicros,_that.link,_that.eventsStream);case ApiMuxInput_FrameReceived() when frameReceived != null:
return frameReceived(_that.nowMicros,_that.link,_that.stream,_that.frame);case ApiMuxInput_LinkLost() when linkLost != null:
return linkLost(_that.nowMicros,_that.link,_that.failure);case ApiMuxInput_TimerFired() when timerFired != null:
return timerFired(_that.nowMicros,_that.timer);case ApiMuxInput_JitterSampled() when jitterSampled != null:
return jitterSampled(_that.nowMicros,_that.jitter,_that.sample);case ApiMuxInput_IoOutcome() when ioOutcome != null:
return ioOutcome(_that.nowMicros,_that.effect,_that.status,_that.failure);case ApiMuxInput_ResolvePendingRequest() when resolvePendingRequest != null:
return resolvePendingRequest(_that.nowMicros,_that.requestId,_that.cancelledEvent);case ApiMuxInput_ClaimAction() when claimAction != null:
return claimAction(_that.nowMicros,_that.ticket);case ApiMuxInput_ActionDone() when actionDone != null:
return actionDone(_that.nowMicros,_that.ticket);case _:
  return null;

}
}

}

/// @nodoc


class ApiMuxInput_ReadyRequested extends ApiMuxInput {
  const ApiMuxInput_ReadyRequested({required this.nowMicros, required this.waiter, this.timeoutMicros}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt waiter;
 final  BigInt? timeoutMicros;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_ReadyRequestedCopyWith<ApiMuxInput_ReadyRequested> get copyWith => _$ApiMuxInput_ReadyRequestedCopyWithImpl<ApiMuxInput_ReadyRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_ReadyRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.waiter, waiter) || other.waiter == waiter)&&(identical(other.timeoutMicros, timeoutMicros) || other.timeoutMicros == timeoutMicros));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,waiter,timeoutMicros);
}

@override
String toString() {
    return 'ApiMuxInput.readyRequested(nowMicros: $nowMicros, waiter: $waiter, timeoutMicros: $timeoutMicros)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_ReadyRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_ReadyRequestedCopyWith(ApiMuxInput_ReadyRequested value, $Res Function(ApiMuxInput_ReadyRequested) _then) = _$ApiMuxInput_ReadyRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt waiter, BigInt? timeoutMicros
});




}
/// @nodoc
class _$ApiMuxInput_ReadyRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_ReadyRequestedCopyWith<$Res> {
  _$ApiMuxInput_ReadyRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_ReadyRequested _self;
  final $Res Function(ApiMuxInput_ReadyRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? waiter = null,Object? timeoutMicros = freezed,}) {
  return _then(ApiMuxInput_ReadyRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,waiter: null == waiter ? _self.waiter : waiter // ignore: cast_nullable_to_non_nullable
as BigInt,timeoutMicros: freezed == timeoutMicros ? _self.timeoutMicros : timeoutMicros // ignore: cast_nullable_to_non_nullable
as BigInt?,
  ));
}


}

/// @nodoc


class ApiMuxInput_WaiterTimedOut extends ApiMuxInput {
  const ApiMuxInput_WaiterTimedOut({required this.nowMicros, required this.waiter}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt waiter;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_WaiterTimedOutCopyWith<ApiMuxInput_WaiterTimedOut> get copyWith => _$ApiMuxInput_WaiterTimedOutCopyWithImpl<ApiMuxInput_WaiterTimedOut>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_WaiterTimedOut&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.waiter, waiter) || other.waiter == waiter));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,waiter);
}

@override
String toString() {
    return 'ApiMuxInput.waiterTimedOut(nowMicros: $nowMicros, waiter: $waiter)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_WaiterTimedOutCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_WaiterTimedOutCopyWith(ApiMuxInput_WaiterTimedOut value, $Res Function(ApiMuxInput_WaiterTimedOut) _then) = _$ApiMuxInput_WaiterTimedOutCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt waiter
});




}
/// @nodoc
class _$ApiMuxInput_WaiterTimedOutCopyWithImpl<$Res>
    implements $ApiMuxInput_WaiterTimedOutCopyWith<$Res> {
  _$ApiMuxInput_WaiterTimedOutCopyWithImpl(this._self, this._then);

  final ApiMuxInput_WaiterTimedOut _self;
  final $Res Function(ApiMuxInput_WaiterTimedOut) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? waiter = null,}) {
  return _then(ApiMuxInput_WaiterTimedOut(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,waiter: null == waiter ? _self.waiter : waiter // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_ReconnectRequested extends ApiMuxInput {
  const ApiMuxInput_ReconnectRequested({required this.nowMicros}): super._();
  

@override final  BigInt nowMicros;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_ReconnectRequestedCopyWith<ApiMuxInput_ReconnectRequested> get copyWith => _$ApiMuxInput_ReconnectRequestedCopyWithImpl<ApiMuxInput_ReconnectRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_ReconnectRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros);
}

@override
String toString() {
    return 'ApiMuxInput.reconnectRequested(nowMicros: $nowMicros)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_ReconnectRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_ReconnectRequestedCopyWith(ApiMuxInput_ReconnectRequested value, $Res Function(ApiMuxInput_ReconnectRequested) _then) = _$ApiMuxInput_ReconnectRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros
});




}
/// @nodoc
class _$ApiMuxInput_ReconnectRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_ReconnectRequestedCopyWith<$Res> {
  _$ApiMuxInput_ReconnectRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_ReconnectRequested _self;
  final $Res Function(ApiMuxInput_ReconnectRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,}) {
  return _then(ApiMuxInput_ReconnectRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_CloseRequested extends ApiMuxInput {
  const ApiMuxInput_CloseRequested({required this.nowMicros}): super._();
  

@override final  BigInt nowMicros;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_CloseRequestedCopyWith<ApiMuxInput_CloseRequested> get copyWith => _$ApiMuxInput_CloseRequestedCopyWithImpl<ApiMuxInput_CloseRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_CloseRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros);
}

@override
String toString() {
    return 'ApiMuxInput.closeRequested(nowMicros: $nowMicros)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_CloseRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_CloseRequestedCopyWith(ApiMuxInput_CloseRequested value, $Res Function(ApiMuxInput_CloseRequested) _then) = _$ApiMuxInput_CloseRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros
});




}
/// @nodoc
class _$ApiMuxInput_CloseRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_CloseRequestedCopyWith<$Res> {
  _$ApiMuxInput_CloseRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_CloseRequested _self;
  final $Res Function(ApiMuxInput_CloseRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,}) {
  return _then(ApiMuxInput_CloseRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_OpenStreamRequested extends ApiMuxInput {
  const ApiMuxInput_OpenStreamRequested({required this.nowMicros, required this.stream, required this.endpoint, required this.payload}): super._();
  

@override final  BigInt nowMicros;
 final  String stream;
 final  String endpoint;
 final  BigInt payload;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_OpenStreamRequestedCopyWith<ApiMuxInput_OpenStreamRequested> get copyWith => _$ApiMuxInput_OpenStreamRequestedCopyWithImpl<ApiMuxInput_OpenStreamRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_OpenStreamRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.endpoint, endpoint) || other.endpoint == endpoint)&&(identical(other.payload, payload) || other.payload == payload));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,stream,endpoint,payload);
}

@override
String toString() {
    return 'ApiMuxInput.openStreamRequested(nowMicros: $nowMicros, stream: $stream, endpoint: $endpoint, payload: $payload)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_OpenStreamRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_OpenStreamRequestedCopyWith(ApiMuxInput_OpenStreamRequested value, $Res Function(ApiMuxInput_OpenStreamRequested) _then) = _$ApiMuxInput_OpenStreamRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, String stream, String endpoint, BigInt payload
});




}
/// @nodoc
class _$ApiMuxInput_OpenStreamRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_OpenStreamRequestedCopyWith<$Res> {
  _$ApiMuxInput_OpenStreamRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_OpenStreamRequested _self;
  final $Res Function(ApiMuxInput_OpenStreamRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? stream = null,Object? endpoint = null,Object? payload = null,}) {
  return _then(ApiMuxInput_OpenStreamRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,endpoint: null == endpoint ? _self.endpoint : endpoint // ignore: cast_nullable_to_non_nullable
as String,payload: null == payload ? _self.payload : payload // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_SendItemRequested extends ApiMuxInput {
  const ApiMuxInput_SendItemRequested({required this.nowMicros, required this.stream, required this.value}): super._();
  

@override final  BigInt nowMicros;
 final  String stream;
 final  BigInt value;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_SendItemRequestedCopyWith<ApiMuxInput_SendItemRequested> get copyWith => _$ApiMuxInput_SendItemRequestedCopyWithImpl<ApiMuxInput_SendItemRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_SendItemRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.value, value) || other.value == value));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,stream,value);
}

@override
String toString() {
    return 'ApiMuxInput.sendItemRequested(nowMicros: $nowMicros, stream: $stream, value: $value)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_SendItemRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_SendItemRequestedCopyWith(ApiMuxInput_SendItemRequested value, $Res Function(ApiMuxInput_SendItemRequested) _then) = _$ApiMuxInput_SendItemRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, String stream, BigInt value
});




}
/// @nodoc
class _$ApiMuxInput_SendItemRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_SendItemRequestedCopyWith<$Res> {
  _$ApiMuxInput_SendItemRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_SendItemRequested _self;
  final $Res Function(ApiMuxInput_SendItemRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? stream = null,Object? value = null,}) {
  return _then(ApiMuxInput_SendItemRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_EndUplinkRequested extends ApiMuxInput {
  const ApiMuxInput_EndUplinkRequested({required this.nowMicros, required this.stream}): super._();
  

@override final  BigInt nowMicros;
 final  String stream;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_EndUplinkRequestedCopyWith<ApiMuxInput_EndUplinkRequested> get copyWith => _$ApiMuxInput_EndUplinkRequestedCopyWithImpl<ApiMuxInput_EndUplinkRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_EndUplinkRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.stream, stream) || other.stream == stream));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,stream);
}

@override
String toString() {
    return 'ApiMuxInput.endUplinkRequested(nowMicros: $nowMicros, stream: $stream)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_EndUplinkRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_EndUplinkRequestedCopyWith(ApiMuxInput_EndUplinkRequested value, $Res Function(ApiMuxInput_EndUplinkRequested) _then) = _$ApiMuxInput_EndUplinkRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, String stream
});




}
/// @nodoc
class _$ApiMuxInput_EndUplinkRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_EndUplinkRequestedCopyWith<$Res> {
  _$ApiMuxInput_EndUplinkRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_EndUplinkRequested _self;
  final $Res Function(ApiMuxInput_EndUplinkRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? stream = null,}) {
  return _then(ApiMuxInput_EndUplinkRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ApiMuxInput_CancelStreamRequested extends ApiMuxInput {
  const ApiMuxInput_CancelStreamRequested({required this.nowMicros, required this.stream}): super._();
  

@override final  BigInt nowMicros;
 final  String stream;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_CancelStreamRequestedCopyWith<ApiMuxInput_CancelStreamRequested> get copyWith => _$ApiMuxInput_CancelStreamRequestedCopyWithImpl<ApiMuxInput_CancelStreamRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_CancelStreamRequested&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.stream, stream) || other.stream == stream));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,stream);
}

@override
String toString() {
    return 'ApiMuxInput.cancelStreamRequested(nowMicros: $nowMicros, stream: $stream)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_CancelStreamRequestedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_CancelStreamRequestedCopyWith(ApiMuxInput_CancelStreamRequested value, $Res Function(ApiMuxInput_CancelStreamRequested) _then) = _$ApiMuxInput_CancelStreamRequestedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, String stream
});




}
/// @nodoc
class _$ApiMuxInput_CancelStreamRequestedCopyWithImpl<$Res>
    implements $ApiMuxInput_CancelStreamRequestedCopyWith<$Res> {
  _$ApiMuxInput_CancelStreamRequestedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_CancelStreamRequested _self;
  final $Res Function(ApiMuxInput_CancelStreamRequested) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? stream = null,}) {
  return _then(ApiMuxInput_CancelStreamRequested(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ApiMuxInput_LinkOpened extends ApiMuxInput {
  const ApiMuxInput_LinkOpened({required this.nowMicros, required this.attempt, required this.link}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt attempt;
 final  BigInt link;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_LinkOpenedCopyWith<ApiMuxInput_LinkOpened> get copyWith => _$ApiMuxInput_LinkOpenedCopyWithImpl<ApiMuxInput_LinkOpened>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_LinkOpened&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.link, link) || other.link == link));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,attempt,link);
}

@override
String toString() {
    return 'ApiMuxInput.linkOpened(nowMicros: $nowMicros, attempt: $attempt, link: $link)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_LinkOpenedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_LinkOpenedCopyWith(ApiMuxInput_LinkOpened value, $Res Function(ApiMuxInput_LinkOpened) _then) = _$ApiMuxInput_LinkOpenedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt attempt, BigInt link
});




}
/// @nodoc
class _$ApiMuxInput_LinkOpenedCopyWithImpl<$Res>
    implements $ApiMuxInput_LinkOpenedCopyWith<$Res> {
  _$ApiMuxInput_LinkOpenedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_LinkOpened _self;
  final $Res Function(ApiMuxInput_LinkOpened) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? attempt = null,Object? link = null,}) {
  return _then(ApiMuxInput_LinkOpened(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as BigInt,link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_LinkOpenFailed extends ApiMuxInput {
  const ApiMuxInput_LinkOpenFailed({required this.nowMicros, required this.attempt, required this.failure}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt attempt;
 final  ApiMuxError failure;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_LinkOpenFailedCopyWith<ApiMuxInput_LinkOpenFailed> get copyWith => _$ApiMuxInput_LinkOpenFailedCopyWithImpl<ApiMuxInput_LinkOpenFailed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_LinkOpenFailed&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,attempt,failure);
}

@override
String toString() {
    return 'ApiMuxInput.linkOpenFailed(nowMicros: $nowMicros, attempt: $attempt, failure: $failure)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_LinkOpenFailedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_LinkOpenFailedCopyWith(ApiMuxInput_LinkOpenFailed value, $Res Function(ApiMuxInput_LinkOpenFailed) _then) = _$ApiMuxInput_LinkOpenFailedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt attempt, ApiMuxError failure
});




}
/// @nodoc
class _$ApiMuxInput_LinkOpenFailedCopyWithImpl<$Res>
    implements $ApiMuxInput_LinkOpenFailedCopyWith<$Res> {
  _$ApiMuxInput_LinkOpenFailedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_LinkOpenFailed _self;
  final $Res Function(ApiMuxInput_LinkOpenFailed) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? attempt = null,Object? failure = null,}) {
  return _then(ApiMuxInput_LinkOpenFailed(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as BigInt,failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ApiMuxError,
  ));
}


}

/// @nodoc


class ApiMuxInput_LinkStarted extends ApiMuxInput {
  const ApiMuxInput_LinkStarted({required this.nowMicros, required this.link, required this.eventsStream}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt link;
 final  String eventsStream;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_LinkStartedCopyWith<ApiMuxInput_LinkStarted> get copyWith => _$ApiMuxInput_LinkStartedCopyWithImpl<ApiMuxInput_LinkStarted>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_LinkStarted&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.link, link) || other.link == link)&&(identical(other.eventsStream, eventsStream) || other.eventsStream == eventsStream));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,link,eventsStream);
}

@override
String toString() {
    return 'ApiMuxInput.linkStarted(nowMicros: $nowMicros, link: $link, eventsStream: $eventsStream)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_LinkStartedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_LinkStartedCopyWith(ApiMuxInput_LinkStarted value, $Res Function(ApiMuxInput_LinkStarted) _then) = _$ApiMuxInput_LinkStartedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt link, String eventsStream
});




}
/// @nodoc
class _$ApiMuxInput_LinkStartedCopyWithImpl<$Res>
    implements $ApiMuxInput_LinkStartedCopyWith<$Res> {
  _$ApiMuxInput_LinkStartedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_LinkStarted _self;
  final $Res Function(ApiMuxInput_LinkStarted) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? link = null,Object? eventsStream = null,}) {
  return _then(ApiMuxInput_LinkStarted(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,eventsStream: null == eventsStream ? _self.eventsStream : eventsStream // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ApiMuxInput_FrameReceived extends ApiMuxInput {
  const ApiMuxInput_FrameReceived({required this.nowMicros, required this.link, required this.stream, required this.frame}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt link;
 final  String stream;
 final  ApiMuxFrame frame;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_FrameReceivedCopyWith<ApiMuxInput_FrameReceived> get copyWith => _$ApiMuxInput_FrameReceivedCopyWithImpl<ApiMuxInput_FrameReceived>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_FrameReceived&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.link, link) || other.link == link)&&(identical(other.stream, stream) || other.stream == stream)&&(identical(other.frame, frame) || other.frame == frame));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,link,stream,frame);
}

@override
String toString() {
    return 'ApiMuxInput.frameReceived(nowMicros: $nowMicros, link: $link, stream: $stream, frame: $frame)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_FrameReceivedCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_FrameReceivedCopyWith(ApiMuxInput_FrameReceived value, $Res Function(ApiMuxInput_FrameReceived) _then) = _$ApiMuxInput_FrameReceivedCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt link, String stream, ApiMuxFrame frame
});


$ApiMuxFrameCopyWith<$Res> get frame;

}
/// @nodoc
class _$ApiMuxInput_FrameReceivedCopyWithImpl<$Res>
    implements $ApiMuxInput_FrameReceivedCopyWith<$Res> {
  _$ApiMuxInput_FrameReceivedCopyWithImpl(this._self, this._then);

  final ApiMuxInput_FrameReceived _self;
  final $Res Function(ApiMuxInput_FrameReceived) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? link = null,Object? stream = null,Object? frame = null,}) {
  return _then(ApiMuxInput_FrameReceived(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,stream: null == stream ? _self.stream : stream // ignore: cast_nullable_to_non_nullable
as String,frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as ApiMuxFrame,
  ));
}

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ApiMuxFrameCopyWith<$Res> get frame {
  
  return $ApiMuxFrameCopyWith<$Res>(_self.frame, (value) {
    return _then(_self.copyWith(frame: value));
  });
}
}

/// @nodoc


class ApiMuxInput_LinkLost extends ApiMuxInput {
  const ApiMuxInput_LinkLost({required this.nowMicros, required this.link, required this.failure}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt link;
 final  ApiMuxError failure;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_LinkLostCopyWith<ApiMuxInput_LinkLost> get copyWith => _$ApiMuxInput_LinkLostCopyWithImpl<ApiMuxInput_LinkLost>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_LinkLost&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.link, link) || other.link == link)&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,link,failure);
}

@override
String toString() {
    return 'ApiMuxInput.linkLost(nowMicros: $nowMicros, link: $link, failure: $failure)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_LinkLostCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_LinkLostCopyWith(ApiMuxInput_LinkLost value, $Res Function(ApiMuxInput_LinkLost) _then) = _$ApiMuxInput_LinkLostCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt link, ApiMuxError failure
});




}
/// @nodoc
class _$ApiMuxInput_LinkLostCopyWithImpl<$Res>
    implements $ApiMuxInput_LinkLostCopyWith<$Res> {
  _$ApiMuxInput_LinkLostCopyWithImpl(this._self, this._then);

  final ApiMuxInput_LinkLost _self;
  final $Res Function(ApiMuxInput_LinkLost) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? link = null,Object? failure = null,}) {
  return _then(ApiMuxInput_LinkLost(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,link: null == link ? _self.link : link // ignore: cast_nullable_to_non_nullable
as BigInt,failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ApiMuxError,
  ));
}


}

/// @nodoc


class ApiMuxInput_TimerFired extends ApiMuxInput {
  const ApiMuxInput_TimerFired({required this.nowMicros, required this.timer}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt timer;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_TimerFiredCopyWith<ApiMuxInput_TimerFired> get copyWith => _$ApiMuxInput_TimerFiredCopyWithImpl<ApiMuxInput_TimerFired>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_TimerFired&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.timer, timer) || other.timer == timer));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,timer);
}

@override
String toString() {
    return 'ApiMuxInput.timerFired(nowMicros: $nowMicros, timer: $timer)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_TimerFiredCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_TimerFiredCopyWith(ApiMuxInput_TimerFired value, $Res Function(ApiMuxInput_TimerFired) _then) = _$ApiMuxInput_TimerFiredCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt timer
});




}
/// @nodoc
class _$ApiMuxInput_TimerFiredCopyWithImpl<$Res>
    implements $ApiMuxInput_TimerFiredCopyWith<$Res> {
  _$ApiMuxInput_TimerFiredCopyWithImpl(this._self, this._then);

  final ApiMuxInput_TimerFired _self;
  final $Res Function(ApiMuxInput_TimerFired) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? timer = null,}) {
  return _then(ApiMuxInput_TimerFired(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,timer: null == timer ? _self.timer : timer // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_JitterSampled extends ApiMuxInput {
  const ApiMuxInput_JitterSampled({required this.nowMicros, required this.jitter, required this.sample}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt jitter;
 final  double sample;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_JitterSampledCopyWith<ApiMuxInput_JitterSampled> get copyWith => _$ApiMuxInput_JitterSampledCopyWithImpl<ApiMuxInput_JitterSampled>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_JitterSampled&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.jitter, jitter) || other.jitter == jitter)&&(identical(other.sample, sample) || other.sample == sample));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,jitter,sample);
}

@override
String toString() {
    return 'ApiMuxInput.jitterSampled(nowMicros: $nowMicros, jitter: $jitter, sample: $sample)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_JitterSampledCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_JitterSampledCopyWith(ApiMuxInput_JitterSampled value, $Res Function(ApiMuxInput_JitterSampled) _then) = _$ApiMuxInput_JitterSampledCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt jitter, double sample
});




}
/// @nodoc
class _$ApiMuxInput_JitterSampledCopyWithImpl<$Res>
    implements $ApiMuxInput_JitterSampledCopyWith<$Res> {
  _$ApiMuxInput_JitterSampledCopyWithImpl(this._self, this._then);

  final ApiMuxInput_JitterSampled _self;
  final $Res Function(ApiMuxInput_JitterSampled) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? jitter = null,Object? sample = null,}) {
  return _then(ApiMuxInput_JitterSampled(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,jitter: null == jitter ? _self.jitter : jitter // ignore: cast_nullable_to_non_nullable
as BigInt,sample: null == sample ? _self.sample : sample // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class ApiMuxInput_IoOutcome extends ApiMuxInput {
  const ApiMuxInput_IoOutcome({required this.nowMicros, required this.effect, required this.status, this.failure}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt effect;
 final  ApiMuxIoStatus status;
 final  ApiMuxError? failure;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_IoOutcomeCopyWith<ApiMuxInput_IoOutcome> get copyWith => _$ApiMuxInput_IoOutcomeCopyWithImpl<ApiMuxInput_IoOutcome>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_IoOutcome&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.effect, effect) || other.effect == effect)&&(identical(other.status, status) || other.status == status)&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,effect,status,failure);
}

@override
String toString() {
    return 'ApiMuxInput.ioOutcome(nowMicros: $nowMicros, effect: $effect, status: $status, failure: $failure)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_IoOutcomeCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_IoOutcomeCopyWith(ApiMuxInput_IoOutcome value, $Res Function(ApiMuxInput_IoOutcome) _then) = _$ApiMuxInput_IoOutcomeCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt effect, ApiMuxIoStatus status, ApiMuxError? failure
});




}
/// @nodoc
class _$ApiMuxInput_IoOutcomeCopyWithImpl<$Res>
    implements $ApiMuxInput_IoOutcomeCopyWith<$Res> {
  _$ApiMuxInput_IoOutcomeCopyWithImpl(this._self, this._then);

  final ApiMuxInput_IoOutcome _self;
  final $Res Function(ApiMuxInput_IoOutcome) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? effect = null,Object? status = null,Object? failure = freezed,}) {
  return _then(ApiMuxInput_IoOutcome(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,effect: null == effect ? _self.effect : effect // ignore: cast_nullable_to_non_nullable
as BigInt,status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as ApiMuxIoStatus,failure: freezed == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ApiMuxError?,
  ));
}


}

/// @nodoc


class ApiMuxInput_ResolvePendingRequest extends ApiMuxInput {
  const ApiMuxInput_ResolvePendingRequest({required this.nowMicros, required this.requestId, required this.cancelledEvent}): super._();
  

@override final  BigInt nowMicros;
 final  String requestId;
 final  BigInt cancelledEvent;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_ResolvePendingRequestCopyWith<ApiMuxInput_ResolvePendingRequest> get copyWith => _$ApiMuxInput_ResolvePendingRequestCopyWithImpl<ApiMuxInput_ResolvePendingRequest>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_ResolvePendingRequest&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.requestId, requestId) || other.requestId == requestId)&&(identical(other.cancelledEvent, cancelledEvent) || other.cancelledEvent == cancelledEvent));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,requestId,cancelledEvent);
}

@override
String toString() {
    return 'ApiMuxInput.resolvePendingRequest(nowMicros: $nowMicros, requestId: $requestId, cancelledEvent: $cancelledEvent)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_ResolvePendingRequestCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_ResolvePendingRequestCopyWith(ApiMuxInput_ResolvePendingRequest value, $Res Function(ApiMuxInput_ResolvePendingRequest) _then) = _$ApiMuxInput_ResolvePendingRequestCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, String requestId, BigInt cancelledEvent
});




}
/// @nodoc
class _$ApiMuxInput_ResolvePendingRequestCopyWithImpl<$Res>
    implements $ApiMuxInput_ResolvePendingRequestCopyWith<$Res> {
  _$ApiMuxInput_ResolvePendingRequestCopyWithImpl(this._self, this._then);

  final ApiMuxInput_ResolvePendingRequest _self;
  final $Res Function(ApiMuxInput_ResolvePendingRequest) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? requestId = null,Object? cancelledEvent = null,}) {
  return _then(ApiMuxInput_ResolvePendingRequest(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,requestId: null == requestId ? _self.requestId : requestId // ignore: cast_nullable_to_non_nullable
as String,cancelledEvent: null == cancelledEvent ? _self.cancelledEvent : cancelledEvent // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_ClaimAction extends ApiMuxInput {
  const ApiMuxInput_ClaimAction({required this.nowMicros, required this.ticket}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt ticket;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_ClaimActionCopyWith<ApiMuxInput_ClaimAction> get copyWith => _$ApiMuxInput_ClaimActionCopyWithImpl<ApiMuxInput_ClaimAction>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_ClaimAction&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.ticket, ticket) || other.ticket == ticket));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,ticket);
}

@override
String toString() {
    return 'ApiMuxInput.claimAction(nowMicros: $nowMicros, ticket: $ticket)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_ClaimActionCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_ClaimActionCopyWith(ApiMuxInput_ClaimAction value, $Res Function(ApiMuxInput_ClaimAction) _then) = _$ApiMuxInput_ClaimActionCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt ticket
});




}
/// @nodoc
class _$ApiMuxInput_ClaimActionCopyWithImpl<$Res>
    implements $ApiMuxInput_ClaimActionCopyWith<$Res> {
  _$ApiMuxInput_ClaimActionCopyWithImpl(this._self, this._then);

  final ApiMuxInput_ClaimAction _self;
  final $Res Function(ApiMuxInput_ClaimAction) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? ticket = null,}) {
  return _then(ApiMuxInput_ClaimAction(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,ticket: null == ticket ? _self.ticket : ticket // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class ApiMuxInput_ActionDone extends ApiMuxInput {
  const ApiMuxInput_ActionDone({required this.nowMicros, required this.ticket}): super._();
  

@override final  BigInt nowMicros;
 final  BigInt ticket;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxInput_ActionDoneCopyWith<ApiMuxInput_ActionDone> get copyWith => _$ApiMuxInput_ActionDoneCopyWithImpl<ApiMuxInput_ActionDone>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxInput_ActionDone&&(identical(other.nowMicros, nowMicros) || other.nowMicros == nowMicros)&&(identical(other.ticket, ticket) || other.ticket == ticket));
}


@override
int get hashCode {
    return Object.hash(runtimeType,nowMicros,ticket);
}

@override
String toString() {
    return 'ApiMuxInput.actionDone(nowMicros: $nowMicros, ticket: $ticket)';
}


}

/// @nodoc
abstract mixin class $ApiMuxInput_ActionDoneCopyWith<$Res> implements $ApiMuxInputCopyWith<$Res> {
  factory $ApiMuxInput_ActionDoneCopyWith(ApiMuxInput_ActionDone value, $Res Function(ApiMuxInput_ActionDone) _then) = _$ApiMuxInput_ActionDoneCopyWithImpl;
@override @useResult
$Res call({
 BigInt nowMicros, BigInt ticket
});




}
/// @nodoc
class _$ApiMuxInput_ActionDoneCopyWithImpl<$Res>
    implements $ApiMuxInput_ActionDoneCopyWith<$Res> {
  _$ApiMuxInput_ActionDoneCopyWithImpl(this._self, this._then);

  final ApiMuxInput_ActionDone _self;
  final $Res Function(ApiMuxInput_ActionDone) _then;

/// Create a copy of ApiMuxInput
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? nowMicros = null,Object? ticket = null,}) {
  return _then(ApiMuxInput_ActionDone(
nowMicros: null == nowMicros ? _self.nowMicros : nowMicros // ignore: cast_nullable_to_non_nullable
as BigInt,ticket: null == ticket ? _self.ticket : ticket // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc
mixin _$ApiMuxPayload {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxPayload);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ApiMuxPayload()';
}


}

/// @nodoc
class $ApiMuxPayloadCopyWith<$Res>  {
$ApiMuxPayloadCopyWith(ApiMuxPayload _, $Res Function(ApiMuxPayload) __);
}


/// Adds pattern-matching-related methods to [ApiMuxPayload].
extension ApiMuxPayloadPatterns on ApiMuxPayload {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ApiMuxPayload_Absent value)?  absent,TResult Function( ApiMuxPayload_Ref value)?  ref,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ApiMuxPayload_Absent() when absent != null:
return absent(_that);case ApiMuxPayload_Ref() when ref != null:
return ref(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ApiMuxPayload_Absent value)  absent,required TResult Function( ApiMuxPayload_Ref value)  ref,}){
final _that = this;
switch (_that) {
case ApiMuxPayload_Absent():
return absent(_that);case ApiMuxPayload_Ref():
return ref(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ApiMuxPayload_Absent value)?  absent,TResult? Function( ApiMuxPayload_Ref value)?  ref,}){
final _that = this;
switch (_that) {
case ApiMuxPayload_Absent() when absent != null:
return absent(_that);case ApiMuxPayload_Ref() when ref != null:
return ref(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  absent,TResult Function( BigInt field0)?  ref,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ApiMuxPayload_Absent() when absent != null:
return absent();case ApiMuxPayload_Ref() when ref != null:
return ref(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  absent,required TResult Function( BigInt field0)  ref,}) {final _that = this;
switch (_that) {
case ApiMuxPayload_Absent():
return absent();case ApiMuxPayload_Ref():
return ref(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  absent,TResult? Function( BigInt field0)?  ref,}) {final _that = this;
switch (_that) {
case ApiMuxPayload_Absent() when absent != null:
return absent();case ApiMuxPayload_Ref() when ref != null:
return ref(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class ApiMuxPayload_Absent extends ApiMuxPayload {
  const ApiMuxPayload_Absent(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxPayload_Absent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ApiMuxPayload.absent()';
}


}




/// @nodoc


class ApiMuxPayload_Ref extends ApiMuxPayload {
  const ApiMuxPayload_Ref(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of ApiMuxPayload
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ApiMuxPayload_RefCopyWith<ApiMuxPayload_Ref> get copyWith => _$ApiMuxPayload_RefCopyWithImpl<ApiMuxPayload_Ref>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ApiMuxPayload_Ref&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'ApiMuxPayload.ref(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $ApiMuxPayload_RefCopyWith<$Res> implements $ApiMuxPayloadCopyWith<$Res> {
  factory $ApiMuxPayload_RefCopyWith(ApiMuxPayload_Ref value, $Res Function(ApiMuxPayload_Ref) _then) = _$ApiMuxPayload_RefCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$ApiMuxPayload_RefCopyWithImpl<$Res>
    implements $ApiMuxPayload_RefCopyWith<$Res> {
  _$ApiMuxPayload_RefCopyWithImpl(this._self, this._then);

  final ApiMuxPayload_Ref _self;
  final $Res Function(ApiMuxPayload_Ref) _then;

/// Create a copy of ApiMuxPayload
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(ApiMuxPayload_Ref(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

// dart format on
