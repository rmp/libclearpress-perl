# -*- mode: cperl; tab-width: 8; indent-tabs-mode: nil; basic-offset: 2 -*-
# vim:ts=8:sw=2:et:sta:sts=2
#########
# Author: rmp
#
package ClearPress::authenticator::session;
use strict;
use warnings;
use Crypt::CBC;
use base qw(ClearPress::authenticator);
use Readonly;
use Carp;
use English qw(-no_match_vars);
use MIME::Base64 qw(encode_base64 decode_base64);
use Digest::SHA qw(hmac_sha256);
use YAML::Tiny qw(Load Dump);

our $VERSION = q[2026.12.13];

#########
# Token layout (before base64):
#   version(1) . iv(16) . AES-256-CBC ciphertext(n*16) . HMAC-SHA256(32)
# The MAC covers version, iv and ciphertext (encrypt-then-MAC) and is
# checked before anything is decrypted. Encryption and MAC keys are
# derived separately from the configured session key.
#
Readonly::Scalar our $TOKEN_VERSION => chr 2;
Readonly::Scalar our $KEY_ENV       => 'CLEARPRESS_SESSION_KEY';
Readonly::Scalar my  $IV_LEN        => 16;
Readonly::Scalar my  $MAC_LEN       => 32;
Readonly::Scalar my  $BLOCK_LEN     => 16;

sub authen_token {
  my ($self, $token) = @_;

  return $self->decode_token($token);
}

sub encode_token {
  my ($self, $user_hash) = @_;

  #########
  # never put credentials in a client-held token
  #
  my %data = %{$user_hash || {}};
  delete $data{password};

  my $iv         = $self->random_bytes($IV_LEN);
  my $cipher     = $self->cipher;
  $cipher->set_initialization_vector($iv);

  my $ciphertext = $cipher->encrypt(Dump(\%data));
  my $payload    = $TOKEN_VERSION . $iv . $ciphertext;
  my $mac        = hmac_sha256($payload, $self->_mac_key);

  return encode_base64($payload . $mac, q[]);
}

sub decode_token {
  my ($self, $token) = @_;

  if(!defined $token || !length $token) {
    return;
  }

  my $raw = decode_base64($token);
  my $min = length($TOKEN_VERSION) + $IV_LEN + $BLOCK_LEN + $MAC_LEN;

  if(length $raw < $min ||
     substr($raw, 0, length $TOKEN_VERSION) ne $TOKEN_VERSION ||
     (length($raw) - $min) % $BLOCK_LEN) {
    carp q[Failed to decode token];
    return;
  }

  my $payload = substr $raw, 0, -$MAC_LEN;
  my $mac     = substr $raw, -$MAC_LEN;

  if(!_constant_time_eq($mac, hmac_sha256($payload, $self->_mac_key))) {
    carp q[Failed to authenticate token];
    return;
  }

  my $iv         = substr $payload, length $TOKEN_VERSION, $IV_LEN;
  my $ciphertext = substr $payload, length($TOKEN_VERSION) + $IV_LEN;

  my $decrypted;
  eval {
    my $cipher = $self->cipher;
    $cipher->set_initialization_vector($iv);
    $decrypted = $cipher->decrypt($ciphertext);
    1;
  } or do {
    carp q[Failed to decrypt token];
    return;
  };

  my $deyamled;
  eval {
    $deyamled = Load($decrypted);
    1;
  } or do {
    carp q[Failed to de-YAML token];
    return;
  };

  if(ref $deyamled ne 'HASH') {
    carp q[Failed to de-YAML token];
    return;
  }

  return $deyamled;
}

sub key {
  my ($self, $key) = @_;

  if(defined $key && length $key) {
    $self->{key} = $key;
    delete $self->{cipher};
    delete $self->{_mac_key};
  }

  if(defined $self->{key} && length $self->{key}) {
    return $self->{key};
  }

  if(defined $ENV{$KEY_ENV} && length $ENV{$KEY_ENV}) {
    return $ENV{$KEY_ENV};
  }

  croak qq[No session key configured. Pass {key => ...} to the constructor or set \$ENV{$KEY_ENV}];
}

sub _derive_key {
  my ($self, $purpose) = @_;
  my $key = $self->key;

  #########
  # HMAC works on bytes; a key with wide characters is used as UTF-8
  #
  if(utf8::is_utf8($key)) {
    utf8::encode($key);
  }

  return hmac_sha256("ClearPress session $purpose", $key);
}

sub _mac_key {
  my $self = shift;
  return $self->{_mac_key} ||= $self->_derive_key('mac');
}

sub cipher {
  my $self = shift;

  if(!$self->{cipher}) {
    $self->{cipher} = Crypt::CBC->new(
                                      -key         => $self->_derive_key('enc'),
                                      -literal_key => 1,
                                      -keysize     => 32,
                                      -cipher      => 'Crypt::Cipher::AES',
                                      -header      => 'none',
                                      -iv          => "\0" x $IV_LEN,
                                     );
  }

  return $self->{cipher};
}

sub _constant_time_eq {
  my ($x, $y) = @_;

  if(length $x != length $y) {
    return;
  }

  my $diff = 0;
  for my $i (0 .. length($x) - 1) {
    $diff |= ord(substr $x, $i, 1) ^ ord(substr $y, $i, 1);
  }

  return !$diff;
}

1;
__END__

=head1 NAME

ClearPress::authenticator::session

=head1 VERSION

$LastChangedRevision: 470 $

=head1 SYNOPSIS

=head1 DESCRIPTION

=head1 SUBROUTINES/METHODS

=head2 authen_token - validate a token, usually from cookie

  my @aResults = $oSession->authen_token($sToken);

=head2 encode_token - encrypt, authenticate and base64 encode user information

Any "password" entry is removed before encoding. The token is
AES-256-CBC encrypted with a random IV and authenticated with
HMAC-SHA256 over the version byte, IV and ciphertext.

  my $sEncoded = $oSession->encode_token($hrUserData);

=head2 decode_token - verify, decrypt and decode a token

Returns undef unless the MAC verifies; nothing is decrypted or parsed
before that. Tokens made by versions before 2026.12.10 are not
accepted, so users must log in again after upgrading.

  my $hrUserData = $oSession->decode_token($sEncoded);

=head2 key - get/set accessor for the session key

  my $sKey = $oSession->key();

The key is taken from the constructor ({key => ...}), this accessor,
or $ENV{CLEARPRESS_SESSION_KEY}, in that order. There is no default:
key() croaks if none is configured. Use a long random value and keep
it secret; anyone holding it can mint sessions for any user.

Separate encryption and MAC keys are derived from it with HMAC-SHA256.

=head2 cipher - a Crypt::CBC object (AES-256-CBC, no header) keyed with the derived encryption key

  my $oCipher = $oSession->cipher();

The IV is set per token by encode_token/decode_token.

=head1 DIAGNOSTICS

=head1 CONFIGURATION AND ENVIRONMENT

=head1 DEPENDENCIES

=over

=item strict

=item warnings

=item Crypt::CBC

=item base

=item ClearPress::authenticator

=item Readonly

=item Carp

=item English

=item MIME::Base64

=item Digest::SHA

=item Crypt::Cipher::AES

=item YAML::Tiny

=back

=head1 INCOMPATIBILITIES

=head1 BUGS AND LIMITATIONS

=head1 AUTHOR

$Author: Roger Pettett$

=head1 LICENSE AND COPYRIGHT

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.

=cut
