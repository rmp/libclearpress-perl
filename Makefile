MAJOR    ?= $(shell date +%Y)
MINOR    ?= $(shell date +%m)
SUB      ?= $(shell date +%d)
PATCH    ?= 1
MD5SUM    = md5sum
SEDI      = sed -i
OS       ?= $(shell uname -s)

ifeq ($(shell uname), Darwin)
        MD5SUM = md5 -r
        SEDI   = sed -i ""
endif

all:	setup
	./Build

versions:
	find lib bin t -type f -exec perl -i -pe 's/VERSION\s+=\s+q[[\d.]+]/VERSION = q[$(MAJOR).$(MINOR).$(SUB)]/g' {} \;

setup:
	perl Build.PL

manifest: setup
	rm -f MANIFEST
	./Build manifest

clean:	setup
	./Build clean
	touch tmp
	rm -rf build.tap MYMETA.yml MYMETA.json _build Build rpmbuild spec tmp *rpm *deb *tar.gz test.db MANIFEST.bak nytprof*

test:	setup
	TEST_AUTHOR=1 ./Build test verbose=1

cover:	setup
	./Build testcover verbose=1

nytcover: setup
	TEST_AUTHOR=1 perl -d:NYTProf Build test
	nytprofmerge nytprof.out*
	nytprofhtml --file nytprof-merged.out

install:	setup
	./Build install

dist:	setup
	./Build dist

docker_build:
	docker build --platform linux/amd64 -t libclearpress-perl-build .

deb: deb_$(OS)

deb_Darwin: docker_build
	docker run -it --rm -v $$(pwd):$$(pwd) -w $$(pwd) libclearpress-perl-build make deb

deb_Linux:	manifest
	make test
	touch tmp
	rm -rf tmp
	mkdir -p tmp/usr/share/perl5
	cp -pR deb-src/* tmp/
	cp tmp/DEBIAN/control.tmpl tmp/DEBIAN/control
	$(SEDI) "s/MAJOR/$(MAJOR)/g" tmp/DEBIAN/control
	$(SEDI) "s/MINOR/$(MINOR)/g" tmp/DEBIAN/control
	$(SEDI) "s/SUB/$(SUB)/g"     tmp/DEBIAN/control
	$(SEDI) "s/PATCH/$(PATCH)/g" tmp/DEBIAN/control
	$(SEDI) "s/RELEASE/$(RELEASE)/g" tmp/DEBIAN/control
	rsync --exclude .svn --exclude .git -va lib/* tmp/usr/share/perl5/
	rsync --exclude .svn --exclude .git -va bin/* tmp/usr/bin/
	find tmp -type f ! -regex '.*\(\bDEBIAN\b\|\.\bsvn\b\|\bdeb-src\b\|\.\bgit\b\|\.\bsass-cache\b\|\.\bnetbeans\b\).*'  -exec $(MD5SUM) {} \; | sed 's/tmp\///' > tmp/DEBIAN/md5sums
	(cd tmp; fakeroot dpkg -b . ../libclearpress-perl-$(MAJOR).$(MINOR).$(SUB)-$(PATCH).deb)

cpan:	clean
	make dist
	cpan-upload ClearPress-v$(MAJOR).$(MINOR).$(SUB)-$(PATCH).tar.gz

#########
# build/test-only dependencies: not runtime Depends/Recommends of the
# binary package (deb-src/DEBIAN/control.tmpl), but needed to run the
# test suite when building it
#
DEB_BUILD_DEPS = libmodule-build-perl libdbd-sqlite3-perl libio-stringy-perl libtest-trap-perl \
                 libtest-number-delta-perl libxml-treebuilder-perl libxml-xpath-perl \
                 libtest-perl-critic-perl libtest-pod-perl libtest-pod-coverage-perl \
                 libtest-kwalitee-perl libtest-distribution-perl

#########
# there are a range of non-core dependencies listed/installed through the debdeps target
# A repository which resolves these dependencies is available at https://psyphi.net/apt/
#
debdeps:
	grep ^Depends deb-src/DEBIAN/control.tmpl  | cut -d : -f 2 | sed -e 's/([^)]*)//g' -e 's/,/ /g' | xargs sudo apt-get install -y
	grep ^Recommends deb-src/DEBIAN/control.tmpl  | cut -d : -f 2 | sed -e 's/([^)]*)//g' -e 's/,/ /g' | xargs sudo apt-get install -y
	sudo apt-get install -y $(DEB_BUILD_DEPS)
