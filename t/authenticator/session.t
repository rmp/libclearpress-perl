# -*- mode: cperl; tab-width: 8; indent-tabs-mode: nil; basic-offset: 2 -*-
# vim:ts=8:sw=2:et:sta:sts=2
use strict;
use warnings;
use Test::More tests => 13;
use MIME::Base64 qw(encode_base64);
use Digest::SHA;
use ClearPress::authenticator::session;
our $TOKEN_VERSION = $ClearPress::authenticator::session::TOKEN_VERSION;
use Test::Trap;

delete $ENV{CLEARPRESS_SESSION_KEY};

our $PKG = 'ClearPress::authenticator::session';

use_ok($PKG);
can_ok($PKG, qw(authen_token));

{
  my $auth = $PKG->new();
  isa_ok($auth, $PKG);
}

{
  my $auth   = $PKG->new({key => 'testkey'});
  my $cipher = $auth->cipher();
  isa_ok($cipher, 'Crypt::CBC');

  is($cipher, $auth->cipher(), 'primed cache cipher');
}

{
  my $auth = $PKG->new();
  trap { $auth->key() };
  like($trap->die, qr/No[ ]session[ ]key[ ]configured/smx, 'no default key');
}

{
  my $auth = $PKG->new({
			key => 'newsecretkey',
		       });
  my $key  = $auth->key();
  is($key, 'newsecretkey', 'key from constructor');
}

{
  my $auth = $PKG->new();
  $auth->key('othersecretkey');
  is($auth->key, 'othersecretkey', 'key from accessor');
}

{
  my $auth = $PKG->new({key => 'testkey'});
  my $ref  = {
	      username => 'dummy',
	      metadata => 'stuff',
	     };
  my $encoded = $auth->encode_token($ref);
  my $decoded = $auth->decode_token($encoded);
  is_deeply($decoded, $ref, 'one-pass encode/decode');

  my $authen = $auth->authen_token($encoded);
  is_deeply($authen, $ref, 'authen_token pass-through to decode_token');
}

{
  my $auth    = $PKG->new({key => 'testkey'});
  my $encoded = encode_base64('corruption');

  trap {
    is($auth->authen_token($encoded), undef, 'failed decrypt');
  };
}


{
  #########
  # correctly authenticated, but not YAML
  #
  my $auth   = $PKG->new({key => 'testkey'});
  my $iv     = "\0" x 16;
  my $cipher = $auth->cipher;
  $cipher->set_initialization_vector($iv);
  my $payload = $TOKEN_VERSION . $iv . $cipher->encrypt("- [unbalanced\n");
  my $encoded = encode_base64($payload . Digest::SHA::hmac_sha256($payload, $auth->_mac_key));

  trap {
    is($auth->authen_token($encoded), undef, 'failed deyaml');
  };
  like($trap->stderr, qr/de-YAML/smx, 'failed at de-YAML, after authentication');
}

