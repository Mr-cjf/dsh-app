// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'channel.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$ChannelEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ChannelEvent()';
}


}

/// @nodoc
class $ChannelEventCopyWith<$Res>  {
$ChannelEventCopyWith(ChannelEvent _, $Res Function(ChannelEvent) __);
}


/// Adds pattern-matching-related methods to [ChannelEvent].
extension ChannelEventPatterns on ChannelEvent {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ChannelEvent_Stdout value)?  stdout,TResult Function( ChannelEvent_Stderr value)?  stderr,TResult Function( ChannelEvent_ExitStatus value)?  exitStatus,TResult Function( ChannelEvent_Eof value)?  eof,TResult Function( ChannelEvent_Close value)?  close,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ChannelEvent_Stdout() when stdout != null:
return stdout(_that);case ChannelEvent_Stderr() when stderr != null:
return stderr(_that);case ChannelEvent_ExitStatus() when exitStatus != null:
return exitStatus(_that);case ChannelEvent_Eof() when eof != null:
return eof(_that);case ChannelEvent_Close() when close != null:
return close(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ChannelEvent_Stdout value)  stdout,required TResult Function( ChannelEvent_Stderr value)  stderr,required TResult Function( ChannelEvent_ExitStatus value)  exitStatus,required TResult Function( ChannelEvent_Eof value)  eof,required TResult Function( ChannelEvent_Close value)  close,}){
final _that = this;
switch (_that) {
case ChannelEvent_Stdout():
return stdout(_that);case ChannelEvent_Stderr():
return stderr(_that);case ChannelEvent_ExitStatus():
return exitStatus(_that);case ChannelEvent_Eof():
return eof(_that);case ChannelEvent_Close():
return close(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ChannelEvent_Stdout value)?  stdout,TResult? Function( ChannelEvent_Stderr value)?  stderr,TResult? Function( ChannelEvent_ExitStatus value)?  exitStatus,TResult? Function( ChannelEvent_Eof value)?  eof,TResult? Function( ChannelEvent_Close value)?  close,}){
final _that = this;
switch (_that) {
case ChannelEvent_Stdout() when stdout != null:
return stdout(_that);case ChannelEvent_Stderr() when stderr != null:
return stderr(_that);case ChannelEvent_ExitStatus() when exitStatus != null:
return exitStatus(_that);case ChannelEvent_Eof() when eof != null:
return eof(_that);case ChannelEvent_Close() when close != null:
return close(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( Uint8List data)?  stdout,TResult Function( Uint8List data)?  stderr,TResult Function( int status)?  exitStatus,TResult Function()?  eof,TResult Function()?  close,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ChannelEvent_Stdout() when stdout != null:
return stdout(_that.data);case ChannelEvent_Stderr() when stderr != null:
return stderr(_that.data);case ChannelEvent_ExitStatus() when exitStatus != null:
return exitStatus(_that.status);case ChannelEvent_Eof() when eof != null:
return eof();case ChannelEvent_Close() when close != null:
return close();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( Uint8List data)  stdout,required TResult Function( Uint8List data)  stderr,required TResult Function( int status)  exitStatus,required TResult Function()  eof,required TResult Function()  close,}) {final _that = this;
switch (_that) {
case ChannelEvent_Stdout():
return stdout(_that.data);case ChannelEvent_Stderr():
return stderr(_that.data);case ChannelEvent_ExitStatus():
return exitStatus(_that.status);case ChannelEvent_Eof():
return eof();case ChannelEvent_Close():
return close();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( Uint8List data)?  stdout,TResult? Function( Uint8List data)?  stderr,TResult? Function( int status)?  exitStatus,TResult? Function()?  eof,TResult? Function()?  close,}) {final _that = this;
switch (_that) {
case ChannelEvent_Stdout() when stdout != null:
return stdout(_that.data);case ChannelEvent_Stderr() when stderr != null:
return stderr(_that.data);case ChannelEvent_ExitStatus() when exitStatus != null:
return exitStatus(_that.status);case ChannelEvent_Eof() when eof != null:
return eof();case ChannelEvent_Close() when close != null:
return close();case _:
  return null;

}
}

}

/// @nodoc


class ChannelEvent_Stdout extends ChannelEvent {
  const ChannelEvent_Stdout({required this.data}): super._();
  

/// Payload of this read; at most the requested maximum size.
 final  Uint8List data;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ChannelEvent_StdoutCopyWith<ChannelEvent_Stdout> get copyWith => _$ChannelEvent_StdoutCopyWithImpl<ChannelEvent_Stdout>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent_Stdout&&const DeepCollectionEquality().equals(other.data, data));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(data));
}

@override
String toString() {
    return 'ChannelEvent.stdout(data: $data)';
}


}

/// @nodoc
abstract mixin class $ChannelEvent_StdoutCopyWith<$Res> implements $ChannelEventCopyWith<$Res> {
  factory $ChannelEvent_StdoutCopyWith(ChannelEvent_Stdout value, $Res Function(ChannelEvent_Stdout) _then) = _$ChannelEvent_StdoutCopyWithImpl;
@useResult
$Res call({
 Uint8List data
});




}
/// @nodoc
class _$ChannelEvent_StdoutCopyWithImpl<$Res>
    implements $ChannelEvent_StdoutCopyWith<$Res> {
  _$ChannelEvent_StdoutCopyWithImpl(this._self, this._then);

  final ChannelEvent_Stdout _self;
  final $Res Function(ChannelEvent_Stdout) _then;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? data = null,}) {
  return _then(ChannelEvent_Stdout(
data: null == data ? _self.data : data // ignore: cast_nullable_to_non_nullable
as Uint8List,
  ));
}


}

/// @nodoc


class ChannelEvent_Stderr extends ChannelEvent {
  const ChannelEvent_Stderr({required this.data}): super._();
  

/// Payload of this read; at most the requested maximum size.
 final  Uint8List data;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ChannelEvent_StderrCopyWith<ChannelEvent_Stderr> get copyWith => _$ChannelEvent_StderrCopyWithImpl<ChannelEvent_Stderr>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent_Stderr&&const DeepCollectionEquality().equals(other.data, data));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(data));
}

@override
String toString() {
    return 'ChannelEvent.stderr(data: $data)';
}


}

/// @nodoc
abstract mixin class $ChannelEvent_StderrCopyWith<$Res> implements $ChannelEventCopyWith<$Res> {
  factory $ChannelEvent_StderrCopyWith(ChannelEvent_Stderr value, $Res Function(ChannelEvent_Stderr) _then) = _$ChannelEvent_StderrCopyWithImpl;
@useResult
$Res call({
 Uint8List data
});




}
/// @nodoc
class _$ChannelEvent_StderrCopyWithImpl<$Res>
    implements $ChannelEvent_StderrCopyWith<$Res> {
  _$ChannelEvent_StderrCopyWithImpl(this._self, this._then);

  final ChannelEvent_Stderr _self;
  final $Res Function(ChannelEvent_Stderr) _then;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? data = null,}) {
  return _then(ChannelEvent_Stderr(
data: null == data ? _self.data : data // ignore: cast_nullable_to_non_nullable
as Uint8List,
  ));
}


}

/// @nodoc


class ChannelEvent_ExitStatus extends ChannelEvent {
  const ChannelEvent_ExitStatus({required this.status}): super._();
  

/// Exit status reported by the server.
 final  int status;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ChannelEvent_ExitStatusCopyWith<ChannelEvent_ExitStatus> get copyWith => _$ChannelEvent_ExitStatusCopyWithImpl<ChannelEvent_ExitStatus>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent_ExitStatus&&(identical(other.status, status) || other.status == status));
}


@override
int get hashCode {
    return Object.hash(runtimeType,status);
}

@override
String toString() {
    return 'ChannelEvent.exitStatus(status: $status)';
}


}

/// @nodoc
abstract mixin class $ChannelEvent_ExitStatusCopyWith<$Res> implements $ChannelEventCopyWith<$Res> {
  factory $ChannelEvent_ExitStatusCopyWith(ChannelEvent_ExitStatus value, $Res Function(ChannelEvent_ExitStatus) _then) = _$ChannelEvent_ExitStatusCopyWithImpl;
@useResult
$Res call({
 int status
});




}
/// @nodoc
class _$ChannelEvent_ExitStatusCopyWithImpl<$Res>
    implements $ChannelEvent_ExitStatusCopyWith<$Res> {
  _$ChannelEvent_ExitStatusCopyWithImpl(this._self, this._then);

  final ChannelEvent_ExitStatus _self;
  final $Res Function(ChannelEvent_ExitStatus) _then;

/// Create a copy of ChannelEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,}) {
  return _then(ChannelEvent_ExitStatus(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class ChannelEvent_Eof extends ChannelEvent {
  const ChannelEvent_Eof(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent_Eof);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ChannelEvent.eof()';
}


}




/// @nodoc


class ChannelEvent_Close extends ChannelEvent {
  const ChannelEvent_Close(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is ChannelEvent_Close);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'ChannelEvent.close()';
}


}




// dart format on
