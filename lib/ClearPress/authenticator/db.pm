# -*- mode: cperl; tab-width: 8; indent-tabs-mode: nil; basic-offset: 2 -*-
# vim:ts=8:sw=2:et:sta:sts=2
#########
# Author: rmp
#
package ClearPress::authenticator::db;
use strict;
use warnings;
use base qw(ClearPress::authenticator Class::Accessor);
use Readonly;
use Carp;
use English qw(-no_match_vars);

our $VERSION = q[2026.12.13];

__PACKAGE__->mk_accessors(qw(dbh));

#########
# bcrypt is the default for new hashes. The unsalted digests below are
# kept only so existing stored passwords can still be verified (and
# then re-hashed - see needs_rehash).
#
our $SUPPORTED_CIPHERS = {
			  bcrypt  => sub { my ($self, $str) = @_; return $self->hash_password($str); },
			  mysql   => sub { my ($self, $str) = @_; $self->dyn_use('Crypt::MySQL'); return Crypt::MySQL::password($str); },
			  mysql41 => sub { my ($self, $str) = @_; $self->dyn_use('Crypt::MySQL'); return Crypt::MySQL::password41($str); },
			  sha1    => sub { my ($self, $str) = @_; $self->dyn_use('Digest::SHA');  return Digest::SHA::sha1_hex($str); },
			  sha128  => sub { my ($self, $str) = @_; $self->dyn_use('Digest::SHA');  return Digest::SHA::sha128_hex($str); },
			  sha256  => sub { my ($self, $str) = @_; $self->dyn_use('Digest::SHA');  return Digest::SHA::sha256_hex($str); },
			  sha384  => sub { my ($self, $str) = @_; $self->dyn_use('Digest::SHA');  return Digest::SHA::sha384_hex($str); },
			  sha512  => sub { my ($self, $str) = @_; $self->dyn_use('Digest::SHA');  return Digest::SHA::sha512_hex($str); },
			  md5     => sub { my ($self, $str) = @_; $self->dyn_use('Digest::MD5');  return Digest::MD5::md5_hex($str); },
			 };
Readonly::Scalar our $DEFAULT_TABLE          => 'user';
Readonly::Scalar our $DEFAULT_USERNAME_FIELD => 'username';
Readonly::Scalar our $DEFAULT_PASSWORD_FIELD => 'pass';
Readonly::Scalar our $DEFAULT_CIPHER         => 'bcrypt';
Readonly::Scalar our $DEFAULT_LEGACY_CIPHER  => 'sha1'; # the pre-bcrypt default
Readonly::Scalar our $DEFAULT_COST           => 12;
Readonly::Scalar our $MIN_COST               => 4;
Readonly::Scalar our $MAX_COST               => 31;
Readonly::Scalar my  $SALT_LEN               => 16;
Readonly::Scalar my  $DUMMY_SALT             => q[.] x 22; # fixed 22-char bcrypt salt for timing-equalisation only
Readonly::Scalar my  $BCRYPT_RE              => qr{\A\$2[aby]\$(\d\d)\$([./[:alnum:]]{22})([./[:alnum:]]{31})\z}smx;

sub table {
  my ($self, $v) = @_;

  if($v) {
    $self->{table} = $v;
  }

  if($self->{table}) {
    return $self->{table};
  }

  return $DEFAULT_TABLE;
}

sub username_field {
  my ($self, $v) = @_;

  if($v) {
    $self->{username_field} = $v;
  }

  if($self->{username_field}) {
    return $self->{username_field};
  }

  return $DEFAULT_USERNAME_FIELD;
}

sub password_field {
  my ($self, $v) = @_;

  if($v) {
    $self->{password_field} = $v;
  }

  if($self->{password_field}) {
    return $self->{password_field};
  }

  return $DEFAULT_PASSWORD_FIELD;
}

sub cipher {
  my ($self, $v) = @_;

  if($v) {
    $self->{cipher} = $v;
  }

  if($self->{cipher}) {
    return $self->{cipher};
  }

  return $DEFAULT_CIPHER;
}

sub cost {
  my ($self, $v) = @_;

  if(defined $v) {
    $self->{cost} = $v;
  }

  my $cost = defined $self->{cost} ? $self->{cost} : $DEFAULT_COST;

  if($cost !~ /\A\d+\z/smx || $cost < $MIN_COST || $cost > $MAX_COST) {
    croak qq[Invalid bcrypt cost: $cost];
  }

  return $cost;
}

sub allow_legacy {
  my ($self, $v) = @_;

  if(defined $v) {
    $self->{allow_legacy} = $v;
  }

  return defined $self->{allow_legacy} ? $self->{allow_legacy} : 1;
}

sub _bcrypt {
  my ($self, $password, $settings) = @_;

  $self->dyn_use('Crypt::Eksblowfish::Bcrypt');

  if(utf8::is_utf8($password)) {
    utf8::encode($password); # local copy
  }

  return Crypt::Eksblowfish::Bcrypt::bcrypt($password, $settings);
}

sub hash_password {
  my ($self, $password) = @_;

  if(!defined $password || !length $password) {
    croak q[Refusing to hash an empty password];
  }

  $self->dyn_use('Crypt::Eksblowfish::Bcrypt');
  my $salt = Crypt::Eksblowfish::Bcrypt::en_base64($self->random_bytes($SALT_LEN));

  return $self->_bcrypt($password, sprintf q[$2a$%02d$%s], $self->cost, $salt); ## no critic (ValuesAndExpressions::RequireInterpolationOfMetachars)
}

sub verify_password {
  my ($self, $password, $stored) = @_;

  if(!defined $password || !length $password ||
     !defined $stored   || !length $stored) {
    return;
  }

  if(my ($cost, $salt, $hash) = $stored =~ $BCRYPT_RE) {
    #########
    # $2b$/$2y$ are the same algorithm as $2a$ for any password this
    # module will hash; Crypt::Eksblowfish only accepts $2a$
    #
    my $computed = $self->_bcrypt($password, qq[\$2a\$$cost\$$salt]);
    return _constant_time_eq(substr($computed, -length $hash), $hash);
  }

  if(!$self->allow_legacy) {
    return;
  }

  my $c_type = $self->cipher;
  if($c_type eq 'bcrypt') {
    $c_type = $DEFAULT_LEGACY_CIPHER;
  }

  my $legacy = $SUPPORTED_CIPHERS->{$c_type};
  if(!$legacy) {
    croak qq[Unsupported cipher: $c_type];
  }

  return _constant_time_eq(lc $legacy->($self, $password), lc $stored);
}

sub needs_rehash {
  my ($self, $stored) = @_;

  my ($cost) = ($stored || q[]) =~ $BCRYPT_RE;

  return !$cost || $cost < $self->cost;
}

sub _constant_time_eq {
  my ($x, $y) = @_;

  if(!defined $x || !defined $y || length $x != length $y) {
    return;
  }

  my $diff = 0;
  for my $i (0 .. length($x) - 1) {
    $diff |= ord(substr $x, $i, 1) ^ ord(substr $y, $i, 1);
  }

  return !$diff;
}

sub authen_credentials {
  my ($self, $ref) = @_;

  if(!$ref ||
     !$ref->{username} ||
     !$ref->{password} ) {
    return;
  }

  my $c_type = $self->cipher;
  if(!$SUPPORTED_CIPHERS->{$c_type}) {
    croak qq[Unsupported cipher: $c_type];
  }

  my $dbh     = $self->dbh();
  my $table   = $self->table;
  my $user_f  = $self->username_field;
  my $pass_f  = $self->password_field;
  my $query   = qq[SELECT $pass_f FROM $table WHERE $user_f=?];
  my $results = $dbh->selectall_arrayref($query, {}, $ref->{username});

  #########
  # Every attempt costs exactly one bcrypt computation at the configured
  # cost - unknown users and legacy-digest users included - so response
  # timing doesn't reveal which usernames exist or how they're stored.
  #
  my $ok     = 0;
  my $bcrypt = 0;

  for my $row (@{$results}) {
    my $stored = $row->[0];
    if(defined $stored && $stored =~ $BCRYPT_RE) {
      $bcrypt++;
    }

    if($self->verify_password($ref->{password}, $stored)) {
      $ok = 1;
      last;
    }
  }

  if(!$bcrypt) {
    $self->_dummy_bcrypt($ref->{password});
  }

  return $ok ? $ref : undef;
}

sub _dummy_bcrypt {
  my ($self, $password) = @_;
  return $self->_bcrypt($password, sprintf q[$2a$%02d$%s], $self->cost, $DUMMY_SALT); ## no critic (ValuesAndExpressions::RequireInterpolationOfMetachars)
}

1;
__END__

=head1 NAME

ClearPress::authenticator::db

=head1 VERSION

$LastChangedRevision: 470 $

=head1 SYNOPSIS

=head1 DESCRIPTION

=head1 SUBROUTINES/METHODS

=head2 table - get/set accessor for database table to use

  $oDBAuth->table('user');
  my $sTable = $oDBAuth->table();

=head2 username_field - get/set accessor for field containing username

  $oDBAuth->username_field('username');
  my $sUsernameField = $oDBAuth->username_field();

=head2 password_field - get/set accessor for field containing password

  $oDBAuth->password_field('pass');
  my $sPasswordField = $oDBAuth->password_field();

=head2 cipher - get/set accessor for the password scheme

  $oDBAuth->cipher('sha1');
  my $sCipher = $oDBAuth->cipher();

Defaults to 'bcrypt'. Stored bcrypt hashes are self-describing
($2a$/$2b$/$2y$) and are always verified as bcrypt. Any other stored
value is treated as a legacy unsalted digest made with this cipher
(or with sha1, the old default, when cipher is 'bcrypt'), as long as
allow_legacy is on. New hashes from hash_password are always bcrypt.

=head2 cost - get/set accessor for the bcrypt work factor (default 12)

  $oDBAuth->cost(12);

=head2 allow_legacy - get/set whether legacy unsalted digests are still accepted (default 1)

  $oDBAuth->allow_legacy(0);

Turn this off once every stored password has been re-hashed.

=head2 hash_password - make a new salted bcrypt hash to store

  my $sStored = $oDBAuth->hash_password($sPassword);

=head2 verify_password - check a password against a stored hash (bcrypt, or a legacy digest)

  my $bOk = $oDBAuth->verify_password($sPassword, $sStored);

=head2 needs_rehash - true if a stored value is a legacy digest or bcrypt below the current cost

  if($oDBAuth->needs_rehash($sStored)) {
    # after a successful login, store $oDBAuth->hash_password($sPassword)
  }

=head2 dbh - get/set accessor for database handle to use for query

  $oDBAuth->dbh($oDBH);
  my $oDBH = $oDBAuth->dbh();

=head2 authen_credentials - attempt to authenticate against database using given username & password

Fetches the stored hash(es) for the username and verifies the password
in Perl, rather than comparing digests in SQL.

  my $hrAuthenticated = $oDBAuth->authen_credentials({username => $sUsername, password => $sPassword});

  returns undef or hashref

=head1 DIAGNOSTICS

=head1 CONFIGURATION AND ENVIRONMENT

=head1 DEPENDENCIES

=over

=item strict

=item warnings

=item base

=item ClearPress::authenticator

=item Readonly

=item Carp

=item English

=item Class::Accessor

=item Crypt::Eksblowfish::Bcrypt

=back

=head1 OPTIONAL DEPENDENCIES

You will probably need one of the following

=over

=item Crypt::URandom

optional; otherwise salts are read from /dev/urandom

=item Crypt::MySQL

for mysql and mysql41 support

=item Digest::SHA

for sha1, sha128, sha256, sha384, sha512 support

=item Digest::MD5

for md5 support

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
