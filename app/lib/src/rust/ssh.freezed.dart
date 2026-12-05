// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'ssh.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$SshError {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError()';
}


}

/// @nodoc
class $SshErrorCopyWith<$Res>  {
$SshErrorCopyWith(SshError _, $Res Function(SshError) __);
}


/// Adds pattern-matching-related methods to [SshError].
extension SshErrorPatterns on SshError {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SshError_Tcp value)?  tcp,TResult Function( SshError_Handshake value)?  handshake,TResult Function( SshError_HandshakeOrder value)?  handshakeOrder,TResult Function( SshError_Auth value)?  auth,TResult Function( SshError_PrivateKey value)?  privateKey,TResult Function( SshError_HostKeyMismatch value)?  hostKeyMismatch,TResult Function( SshError_HostKeyRejected value)?  hostKeyRejected,TResult Function( SshError_HostKeyUnverified value)?  hostKeyUnverified,TResult Function( SshError_TunnelRefused value)?  tunnelRefused,TResult Function( SshError_Timeout value)?  timeout,TResult Function( SshError_Cancelled value)?  cancelled,TResult Function( SshError_Io value)?  io,TResult Function( SshError_SessionClosed value)?  sessionClosed,TResult Function( SshError_ChannelClosed value)?  channelClosed,TResult Function( SshError_ChannelBusy value)?  channelBusy,TResult Function( SshError_WriteTooLarge value)?  writeTooLarge,TResult Function( SshError_BudgetWouldBlock value)?  budgetWouldBlock,TResult Function( SshError_Internal value)?  internal,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SshError_Tcp() when tcp != null:
return tcp(_that);case SshError_Handshake() when handshake != null:
return handshake(_that);case SshError_HandshakeOrder() when handshakeOrder != null:
return handshakeOrder(_that);case SshError_Auth() when auth != null:
return auth(_that);case SshError_PrivateKey() when privateKey != null:
return privateKey(_that);case SshError_HostKeyMismatch() when hostKeyMismatch != null:
return hostKeyMismatch(_that);case SshError_HostKeyRejected() when hostKeyRejected != null:
return hostKeyRejected(_that);case SshError_HostKeyUnverified() when hostKeyUnverified != null:
return hostKeyUnverified(_that);case SshError_TunnelRefused() when tunnelRefused != null:
return tunnelRefused(_that);case SshError_Timeout() when timeout != null:
return timeout(_that);case SshError_Cancelled() when cancelled != null:
return cancelled(_that);case SshError_Io() when io != null:
return io(_that);case SshError_SessionClosed() when sessionClosed != null:
return sessionClosed(_that);case SshError_ChannelClosed() when channelClosed != null:
return channelClosed(_that);case SshError_ChannelBusy() when channelBusy != null:
return channelBusy(_that);case SshError_WriteTooLarge() when writeTooLarge != null:
return writeTooLarge(_that);case SshError_BudgetWouldBlock() when budgetWouldBlock != null:
return budgetWouldBlock(_that);case SshError_Internal() when internal != null:
return internal(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SshError_Tcp value)  tcp,required TResult Function( SshError_Handshake value)  handshake,required TResult Function( SshError_HandshakeOrder value)  handshakeOrder,required TResult Function( SshError_Auth value)  auth,required TResult Function( SshError_PrivateKey value)  privateKey,required TResult Function( SshError_HostKeyMismatch value)  hostKeyMismatch,required TResult Function( SshError_HostKeyRejected value)  hostKeyRejected,required TResult Function( SshError_HostKeyUnverified value)  hostKeyUnverified,required TResult Function( SshError_TunnelRefused value)  tunnelRefused,required TResult Function( SshError_Timeout value)  timeout,required TResult Function( SshError_Cancelled value)  cancelled,required TResult Function( SshError_Io value)  io,required TResult Function( SshError_SessionClosed value)  sessionClosed,required TResult Function( SshError_ChannelClosed value)  channelClosed,required TResult Function( SshError_ChannelBusy value)  channelBusy,required TResult Function( SshError_WriteTooLarge value)  writeTooLarge,required TResult Function( SshError_BudgetWouldBlock value)  budgetWouldBlock,required TResult Function( SshError_Internal value)  internal,}){
final _that = this;
switch (_that) {
case SshError_Tcp():
return tcp(_that);case SshError_Handshake():
return handshake(_that);case SshError_HandshakeOrder():
return handshakeOrder(_that);case SshError_Auth():
return auth(_that);case SshError_PrivateKey():
return privateKey(_that);case SshError_HostKeyMismatch():
return hostKeyMismatch(_that);case SshError_HostKeyRejected():
return hostKeyRejected(_that);case SshError_HostKeyUnverified():
return hostKeyUnverified(_that);case SshError_TunnelRefused():
return tunnelRefused(_that);case SshError_Timeout():
return timeout(_that);case SshError_Cancelled():
return cancelled(_that);case SshError_Io():
return io(_that);case SshError_SessionClosed():
return sessionClosed(_that);case SshError_ChannelClosed():
return channelClosed(_that);case SshError_ChannelBusy():
return channelBusy(_that);case SshError_WriteTooLarge():
return writeTooLarge(_that);case SshError_BudgetWouldBlock():
return budgetWouldBlock(_that);case SshError_Internal():
return internal(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SshError_Tcp value)?  tcp,TResult? Function( SshError_Handshake value)?  handshake,TResult? Function( SshError_HandshakeOrder value)?  handshakeOrder,TResult? Function( SshError_Auth value)?  auth,TResult? Function( SshError_PrivateKey value)?  privateKey,TResult? Function( SshError_HostKeyMismatch value)?  hostKeyMismatch,TResult? Function( SshError_HostKeyRejected value)?  hostKeyRejected,TResult? Function( SshError_HostKeyUnverified value)?  hostKeyUnverified,TResult? Function( SshError_TunnelRefused value)?  tunnelRefused,TResult? Function( SshError_Timeout value)?  timeout,TResult? Function( SshError_Cancelled value)?  cancelled,TResult? Function( SshError_Io value)?  io,TResult? Function( SshError_SessionClosed value)?  sessionClosed,TResult? Function( SshError_ChannelClosed value)?  channelClosed,TResult? Function( SshError_ChannelBusy value)?  channelBusy,TResult? Function( SshError_WriteTooLarge value)?  writeTooLarge,TResult? Function( SshError_BudgetWouldBlock value)?  budgetWouldBlock,TResult? Function( SshError_Internal value)?  internal,}){
final _that = this;
switch (_that) {
case SshError_Tcp() when tcp != null:
return tcp(_that);case SshError_Handshake() when handshake != null:
return handshake(_that);case SshError_HandshakeOrder() when handshakeOrder != null:
return handshakeOrder(_that);case SshError_Auth() when auth != null:
return auth(_that);case SshError_PrivateKey() when privateKey != null:
return privateKey(_that);case SshError_HostKeyMismatch() when hostKeyMismatch != null:
return hostKeyMismatch(_that);case SshError_HostKeyRejected() when hostKeyRejected != null:
return hostKeyRejected(_that);case SshError_HostKeyUnverified() when hostKeyUnverified != null:
return hostKeyUnverified(_that);case SshError_TunnelRefused() when tunnelRefused != null:
return tunnelRefused(_that);case SshError_Timeout() when timeout != null:
return timeout(_that);case SshError_Cancelled() when cancelled != null:
return cancelled(_that);case SshError_Io() when io != null:
return io(_that);case SshError_SessionClosed() when sessionClosed != null:
return sessionClosed(_that);case SshError_ChannelClosed() when channelClosed != null:
return channelClosed(_that);case SshError_ChannelBusy() when channelBusy != null:
return channelBusy(_that);case SshError_WriteTooLarge() when writeTooLarge != null:
return writeTooLarge(_that);case SshError_BudgetWouldBlock() when budgetWouldBlock != null:
return budgetWouldBlock(_that);case SshError_Internal() when internal != null:
return internal(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String field0)?  tcp,TResult Function( String field0)?  handshake,TResult Function( String field0)?  handshakeOrder,TResult Function( String field0)?  auth,TResult Function( String field0)?  privateKey,TResult Function( String expected,  String actual)?  hostKeyMismatch,TResult Function()?  hostKeyRejected,TResult Function()?  hostKeyUnverified,TResult Function()?  tunnelRefused,TResult Function()?  timeout,TResult Function()?  cancelled,TResult Function( String field0)?  io,TResult Function()?  sessionClosed,TResult Function()?  channelClosed,TResult Function()?  channelBusy,TResult Function( BigInt limit,  BigInt requested)?  writeTooLarge,TResult Function()?  budgetWouldBlock,TResult Function( String field0)?  internal,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SshError_Tcp() when tcp != null:
return tcp(_that.field0);case SshError_Handshake() when handshake != null:
return handshake(_that.field0);case SshError_HandshakeOrder() when handshakeOrder != null:
return handshakeOrder(_that.field0);case SshError_Auth() when auth != null:
return auth(_that.field0);case SshError_PrivateKey() when privateKey != null:
return privateKey(_that.field0);case SshError_HostKeyMismatch() when hostKeyMismatch != null:
return hostKeyMismatch(_that.expected,_that.actual);case SshError_HostKeyRejected() when hostKeyRejected != null:
return hostKeyRejected();case SshError_HostKeyUnverified() when hostKeyUnverified != null:
return hostKeyUnverified();case SshError_TunnelRefused() when tunnelRefused != null:
return tunnelRefused();case SshError_Timeout() when timeout != null:
return timeout();case SshError_Cancelled() when cancelled != null:
return cancelled();case SshError_Io() when io != null:
return io(_that.field0);case SshError_SessionClosed() when sessionClosed != null:
return sessionClosed();case SshError_ChannelClosed() when channelClosed != null:
return channelClosed();case SshError_ChannelBusy() when channelBusy != null:
return channelBusy();case SshError_WriteTooLarge() when writeTooLarge != null:
return writeTooLarge(_that.limit,_that.requested);case SshError_BudgetWouldBlock() when budgetWouldBlock != null:
return budgetWouldBlock();case SshError_Internal() when internal != null:
return internal(_that.field0);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String field0)  tcp,required TResult Function( String field0)  handshake,required TResult Function( String field0)  handshakeOrder,required TResult Function( String field0)  auth,required TResult Function( String field0)  privateKey,required TResult Function( String expected,  String actual)  hostKeyMismatch,required TResult Function()  hostKeyRejected,required TResult Function()  hostKeyUnverified,required TResult Function()  tunnelRefused,required TResult Function()  timeout,required TResult Function()  cancelled,required TResult Function( String field0)  io,required TResult Function()  sessionClosed,required TResult Function()  channelClosed,required TResult Function()  channelBusy,required TResult Function( BigInt limit,  BigInt requested)  writeTooLarge,required TResult Function()  budgetWouldBlock,required TResult Function( String field0)  internal,}) {final _that = this;
switch (_that) {
case SshError_Tcp():
return tcp(_that.field0);case SshError_Handshake():
return handshake(_that.field0);case SshError_HandshakeOrder():
return handshakeOrder(_that.field0);case SshError_Auth():
return auth(_that.field0);case SshError_PrivateKey():
return privateKey(_that.field0);case SshError_HostKeyMismatch():
return hostKeyMismatch(_that.expected,_that.actual);case SshError_HostKeyRejected():
return hostKeyRejected();case SshError_HostKeyUnverified():
return hostKeyUnverified();case SshError_TunnelRefused():
return tunnelRefused();case SshError_Timeout():
return timeout();case SshError_Cancelled():
return cancelled();case SshError_Io():
return io(_that.field0);case SshError_SessionClosed():
return sessionClosed();case SshError_ChannelClosed():
return channelClosed();case SshError_ChannelBusy():
return channelBusy();case SshError_WriteTooLarge():
return writeTooLarge(_that.limit,_that.requested);case SshError_BudgetWouldBlock():
return budgetWouldBlock();case SshError_Internal():
return internal(_that.field0);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String field0)?  tcp,TResult? Function( String field0)?  handshake,TResult? Function( String field0)?  handshakeOrder,TResult? Function( String field0)?  auth,TResult? Function( String field0)?  privateKey,TResult? Function( String expected,  String actual)?  hostKeyMismatch,TResult? Function()?  hostKeyRejected,TResult? Function()?  hostKeyUnverified,TResult? Function()?  tunnelRefused,TResult? Function()?  timeout,TResult? Function()?  cancelled,TResult? Function( String field0)?  io,TResult? Function()?  sessionClosed,TResult? Function()?  channelClosed,TResult? Function()?  channelBusy,TResult? Function( BigInt limit,  BigInt requested)?  writeTooLarge,TResult? Function()?  budgetWouldBlock,TResult? Function( String field0)?  internal,}) {final _that = this;
switch (_that) {
case SshError_Tcp() when tcp != null:
return tcp(_that.field0);case SshError_Handshake() when handshake != null:
return handshake(_that.field0);case SshError_HandshakeOrder() when handshakeOrder != null:
return handshakeOrder(_that.field0);case SshError_Auth() when auth != null:
return auth(_that.field0);case SshError_PrivateKey() when privateKey != null:
return privateKey(_that.field0);case SshError_HostKeyMismatch() when hostKeyMismatch != null:
return hostKeyMismatch(_that.expected,_that.actual);case SshError_HostKeyRejected() when hostKeyRejected != null:
return hostKeyRejected();case SshError_HostKeyUnverified() when hostKeyUnverified != null:
return hostKeyUnverified();case SshError_TunnelRefused() when tunnelRefused != null:
return tunnelRefused();case SshError_Timeout() when timeout != null:
return timeout();case SshError_Cancelled() when cancelled != null:
return cancelled();case SshError_Io() when io != null:
return io(_that.field0);case SshError_SessionClosed() when sessionClosed != null:
return sessionClosed();case SshError_ChannelClosed() when channelClosed != null:
return channelClosed();case SshError_ChannelBusy() when channelBusy != null:
return channelBusy();case SshError_WriteTooLarge() when writeTooLarge != null:
return writeTooLarge(_that.limit,_that.requested);case SshError_BudgetWouldBlock() when budgetWouldBlock != null:
return budgetWouldBlock();case SshError_Internal() when internal != null:
return internal(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class SshError_Tcp extends SshError {
  const SshError_Tcp(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_TcpCopyWith<SshError_Tcp> get copyWith => _$SshError_TcpCopyWithImpl<SshError_Tcp>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Tcp&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.tcp(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_TcpCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_TcpCopyWith(SshError_Tcp value, $Res Function(SshError_Tcp) _then) = _$SshError_TcpCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_TcpCopyWithImpl<$Res>
    implements $SshError_TcpCopyWith<$Res> {
  _$SshError_TcpCopyWithImpl(this._self, this._then);

  final SshError_Tcp _self;
  final $Res Function(SshError_Tcp) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_Tcp(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_Handshake extends SshError {
  const SshError_Handshake(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_HandshakeCopyWith<SshError_Handshake> get copyWith => _$SshError_HandshakeCopyWithImpl<SshError_Handshake>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Handshake&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.handshake(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_HandshakeCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_HandshakeCopyWith(SshError_Handshake value, $Res Function(SshError_Handshake) _then) = _$SshError_HandshakeCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_HandshakeCopyWithImpl<$Res>
    implements $SshError_HandshakeCopyWith<$Res> {
  _$SshError_HandshakeCopyWithImpl(this._self, this._then);

  final SshError_Handshake _self;
  final $Res Function(SshError_Handshake) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_Handshake(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_HandshakeOrder extends SshError {
  const SshError_HandshakeOrder(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_HandshakeOrderCopyWith<SshError_HandshakeOrder> get copyWith => _$SshError_HandshakeOrderCopyWithImpl<SshError_HandshakeOrder>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_HandshakeOrder&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.handshakeOrder(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_HandshakeOrderCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_HandshakeOrderCopyWith(SshError_HandshakeOrder value, $Res Function(SshError_HandshakeOrder) _then) = _$SshError_HandshakeOrderCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_HandshakeOrderCopyWithImpl<$Res>
    implements $SshError_HandshakeOrderCopyWith<$Res> {
  _$SshError_HandshakeOrderCopyWithImpl(this._self, this._then);

  final SshError_HandshakeOrder _self;
  final $Res Function(SshError_HandshakeOrder) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_HandshakeOrder(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_Auth extends SshError {
  const SshError_Auth(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_AuthCopyWith<SshError_Auth> get copyWith => _$SshError_AuthCopyWithImpl<SshError_Auth>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Auth&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.auth(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_AuthCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_AuthCopyWith(SshError_Auth value, $Res Function(SshError_Auth) _then) = _$SshError_AuthCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_AuthCopyWithImpl<$Res>
    implements $SshError_AuthCopyWith<$Res> {
  _$SshError_AuthCopyWithImpl(this._self, this._then);

  final SshError_Auth _self;
  final $Res Function(SshError_Auth) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_Auth(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_PrivateKey extends SshError {
  const SshError_PrivateKey(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_PrivateKeyCopyWith<SshError_PrivateKey> get copyWith => _$SshError_PrivateKeyCopyWithImpl<SshError_PrivateKey>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_PrivateKey&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.privateKey(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_PrivateKeyCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_PrivateKeyCopyWith(SshError_PrivateKey value, $Res Function(SshError_PrivateKey) _then) = _$SshError_PrivateKeyCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_PrivateKeyCopyWithImpl<$Res>
    implements $SshError_PrivateKeyCopyWith<$Res> {
  _$SshError_PrivateKeyCopyWithImpl(this._self, this._then);

  final SshError_PrivateKey _self;
  final $Res Function(SshError_PrivateKey) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_PrivateKey(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_HostKeyMismatch extends SshError {
  const SshError_HostKeyMismatch({required this.expected, required this.actual}): super._();
  

/// Fingerprint stored for this host.
 final  String expected;
/// Fingerprint the server presented now.
 final  String actual;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_HostKeyMismatchCopyWith<SshError_HostKeyMismatch> get copyWith => _$SshError_HostKeyMismatchCopyWithImpl<SshError_HostKeyMismatch>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_HostKeyMismatch&&(identical(other.expected, expected) || other.expected == expected)&&(identical(other.actual, actual) || other.actual == actual));
}


@override
int get hashCode {
    return Object.hash(runtimeType,expected,actual);
}

@override
String toString() {
    return 'SshError.hostKeyMismatch(expected: $expected, actual: $actual)';
}


}

/// @nodoc
abstract mixin class $SshError_HostKeyMismatchCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_HostKeyMismatchCopyWith(SshError_HostKeyMismatch value, $Res Function(SshError_HostKeyMismatch) _then) = _$SshError_HostKeyMismatchCopyWithImpl;
@useResult
$Res call({
 String expected, String actual
});




}
/// @nodoc
class _$SshError_HostKeyMismatchCopyWithImpl<$Res>
    implements $SshError_HostKeyMismatchCopyWith<$Res> {
  _$SshError_HostKeyMismatchCopyWithImpl(this._self, this._then);

  final SshError_HostKeyMismatch _self;
  final $Res Function(SshError_HostKeyMismatch) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? expected = null,Object? actual = null,}) {
  return _then(SshError_HostKeyMismatch(
expected: null == expected ? _self.expected : expected // ignore: cast_nullable_to_non_nullable
as String,actual: null == actual ? _self.actual : actual // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_HostKeyRejected extends SshError {
  const SshError_HostKeyRejected(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_HostKeyRejected);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.hostKeyRejected()';
}


}




/// @nodoc


class SshError_HostKeyUnverified extends SshError {
  const SshError_HostKeyUnverified(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_HostKeyUnverified);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.hostKeyUnverified()';
}


}




/// @nodoc


class SshError_TunnelRefused extends SshError {
  const SshError_TunnelRefused(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_TunnelRefused);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.tunnelRefused()';
}


}




/// @nodoc


class SshError_Timeout extends SshError {
  const SshError_Timeout(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Timeout);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.timeout()';
}


}




/// @nodoc


class SshError_Cancelled extends SshError {
  const SshError_Cancelled(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Cancelled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.cancelled()';
}


}




/// @nodoc


class SshError_Io extends SshError {
  const SshError_Io(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_IoCopyWith<SshError_Io> get copyWith => _$SshError_IoCopyWithImpl<SshError_Io>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Io&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.io(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_IoCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_IoCopyWith(SshError_Io value, $Res Function(SshError_Io) _then) = _$SshError_IoCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_IoCopyWithImpl<$Res>
    implements $SshError_IoCopyWith<$Res> {
  _$SshError_IoCopyWithImpl(this._self, this._then);

  final SshError_Io _self;
  final $Res Function(SshError_Io) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_Io(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SshError_SessionClosed extends SshError {
  const SshError_SessionClosed(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_SessionClosed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.sessionClosed()';
}


}




/// @nodoc


class SshError_ChannelClosed extends SshError {
  const SshError_ChannelClosed(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_ChannelClosed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.channelClosed()';
}


}




/// @nodoc


class SshError_ChannelBusy extends SshError {
  const SshError_ChannelBusy(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_ChannelBusy);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.channelBusy()';
}


}




/// @nodoc


class SshError_WriteTooLarge extends SshError {
  const SshError_WriteTooLarge({required this.limit, required this.requested}): super._();
  

/// Largest accepted block, in bytes.
 final  BigInt limit;
/// Size the caller asked for, in bytes.
 final  BigInt requested;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_WriteTooLargeCopyWith<SshError_WriteTooLarge> get copyWith => _$SshError_WriteTooLargeCopyWithImpl<SshError_WriteTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_WriteTooLarge&&(identical(other.limit, limit) || other.limit == limit)&&(identical(other.requested, requested) || other.requested == requested));
}


@override
int get hashCode {
    return Object.hash(runtimeType,limit,requested);
}

@override
String toString() {
    return 'SshError.writeTooLarge(limit: $limit, requested: $requested)';
}


}

/// @nodoc
abstract mixin class $SshError_WriteTooLargeCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_WriteTooLargeCopyWith(SshError_WriteTooLarge value, $Res Function(SshError_WriteTooLarge) _then) = _$SshError_WriteTooLargeCopyWithImpl;
@useResult
$Res call({
 BigInt limit, BigInt requested
});




}
/// @nodoc
class _$SshError_WriteTooLargeCopyWithImpl<$Res>
    implements $SshError_WriteTooLargeCopyWith<$Res> {
  _$SshError_WriteTooLargeCopyWithImpl(this._self, this._then);

  final SshError_WriteTooLarge _self;
  final $Res Function(SshError_WriteTooLarge) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? limit = null,Object? requested = null,}) {
  return _then(SshError_WriteTooLarge(
limit: null == limit ? _self.limit : limit // ignore: cast_nullable_to_non_nullable
as BigInt,requested: null == requested ? _self.requested : requested // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class SshError_BudgetWouldBlock extends SshError {
  const SshError_BudgetWouldBlock(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_BudgetWouldBlock);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SshError.budgetWouldBlock()';
}


}




/// @nodoc


class SshError_Internal extends SshError {
  const SshError_Internal(this.field0): super._();
  

 final  String field0;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SshError_InternalCopyWith<SshError_Internal> get copyWith => _$SshError_InternalCopyWithImpl<SshError_Internal>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SshError_Internal&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'SshError.internal(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SshError_InternalCopyWith<$Res> implements $SshErrorCopyWith<$Res> {
  factory $SshError_InternalCopyWith(SshError_Internal value, $Res Function(SshError_Internal) _then) = _$SshError_InternalCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SshError_InternalCopyWithImpl<$Res>
    implements $SshError_InternalCopyWith<$Res> {
  _$SshError_InternalCopyWithImpl(this._self, this._then);

  final SshError_Internal _self;
  final $Res Function(SshError_Internal) _then;

/// Create a copy of SshError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SshError_Internal(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on
