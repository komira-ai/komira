"""The pinned Sphinx that builds the Python SDK's API reference (README.md),
and every distribution it requires on Linux x86_64 with CPython 3.13, each a
wheel pinned by sha256 and size and downloaded like every other pin
(`pinned_file`): no source distribution is built and pip never runs.

`SPHINX_WHEELS` is [{name, version, url, sha256, size, license}], one per
distribution, by name: Sphinx 9.2.0 (it requires CPython 3.13 or newer, the
interpreter of `//third_party/python:cpython`), its theme alabaster, docutils,
Jinja2, Pygments and the rest of its `Requires-Dist`, with requests and what
requests requires (Sphinx imports it for its link checker and intersphinx; the reference
fetches nothing). Every one is a pure-Python wheel but MarkupSafe's, whose
CPython 3.13 manylinux wheel is pinned. The install driver
(python/tests/wheel_install_run.py) holds the list to be complete: a
requirement no wheel here meets fails the install. `colorama` is required on
Windows alone and babel's `pytz` below Python 3.9 alone, so neither is here.

The licence is the distribution's own, as its metadata declares it; no test
holds it to the wheel's licence files. None of these is shipped: they run in
the build, and what the reference keeps of them is Sphinx's theme files
(`_static/`), under Sphinx's and alabaster's BSD licences.
"""

def _file(url):
    return url.rsplit("/", 1)[1]

_PINS = [
    {"name": "alabaster", "version": "1.0.0", "url": "https://files.pythonhosted.org/packages/7e/b3/6b4067be973ae96ba0d615946e314c5ae35f9f993eca561b356540bb0c2b/alabaster-1.0.0-py3-none-any.whl", "sha256": "fc6786402dc3fcb2de3cabd5fe455a2db534b371124f1f21de8731783dec828b", "size": 13929, "license": "BSD-3-Clause"},
    {"name": "babel", "version": "2.18.0", "url": "https://files.pythonhosted.org/packages/77/f5/21d2de20e8b8b0408f0681956ca2c69f1320a3848ac50e6e7f39c6159675/babel-2.18.0-py3-none-any.whl", "sha256": "e2b422b277c2b9a9630c1d7903c2a00d0830c409c59ac8cae9081c92f1aeba35", "size": 10196845, "license": "BSD-3-Clause"},
    {"name": "certifi", "version": "2026.10.23", "url": "https://files.pythonhosted.org/packages/32/d1/a3652fe2c19134d0d15922177821d863cbd7e842d53a21bbe7e8e3a1b5ac/certifi-2026.10.23-py3-none-any.whl", "sha256": "e9b54de76e530bb6cf0ccd036787103acb58fd42ba930ea8bf948ddbaa2f61d1", "size": 135082, "license": "MPL-2.0"},
    {"name": "charset-normalizer", "version": "3.5.2", "url": "https://files.pythonhosted.org/packages/fc/ad/d07d7862a62ffa6d79d68074d14823243dd235a77c45262acbf6adeb28bf/charset_normalizer-3.5.2-py3-none-any.whl", "sha256": "b6b751274acb69d77b3323d6b7dbaa3c7fdfc1eb829b7eb61d262f32e1af9685", "size": 68872, "license": "MIT"},
    {"name": "docutils", "version": "0.23", "url": "https://files.pythonhosted.org/packages/32/91/30151a39f7570f448ed84529390628a651d7f27c87d73c9b887f8189695e/docutils-0.23-py3-none-any.whl", "sha256": "25d013af9bf23bc1c7b2b093dff4208166c53a94786c9e447808335ef1185fea", "size": 634701, "license": "BSD-2-Clause AND LicenseRef-Public-Domain"},
    {"name": "idna", "version": "3.20", "url": "https://files.pythonhosted.org/packages/58/a2/bb081bab032533a855d44de1d56f8e8426114ff1ba5d1f07a438a0a654f8/idna-3.20-py3-none-any.whl", "sha256": "ab7ae7122974553370f0bdb919e1a960b2cd1bc1ef0276416d896db81c14582c", "size": 69583, "license": "BSD-3-Clause"},
    {"name": "imagesize", "version": "2.0.1", "url": "https://files.pythonhosted.org/packages/01/f9/575c8d760eae1fc99651b7cc5efd96ad5379ca4d6b53750b0fb4fe983f34/imagesize-2.0.1-py3-none-any.whl", "sha256": "ea0c9a0384df69ed86a943a15cde37d0360b82491b3910dc2215e202e62b5b02", "size": 14794, "license": "MIT"},
    {"name": "jinja2", "version": "3.1.6", "url": "https://files.pythonhosted.org/packages/62/a1/3d680cbfd5f4b8f15abc1d571870c5fc3e594bb582bc3b64ea099db13e56/jinja2-3.1.6-py3-none-any.whl", "sha256": "85ece4451f492d0c13c5dd7c13a64681a86afae63a5f347908daf103ce6d2f67", "size": 134899, "license": "BSD-3-Clause"},
    {"name": "markupsafe", "version": "3.0.4", "url": "https://files.pythonhosted.org/packages/63/e0/cec6865dfe88cb48fedd4b20aed6af5158e41092adcbf3e028bcc6ec2108/markupsafe-3.0.4-cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_28_x86_64.whl", "sha256": "434139499bb20b502ed3baa1f169e618f924a97e7a777fea1a49446d80106cf6", "size": 23017, "license": "BSD-3-Clause"},
    {"name": "packaging", "version": "26.3", "url": "https://files.pythonhosted.org/packages/63/34/ba1c580383c9eada3711951fef0795c80b829a078d72188184bcab9dd527/packaging-26.3-py3-none-any.whl", "sha256": "d7193f7c8e4e93f444fde0262bf90af30e16fa0ad0ad44cb553c87339b23cd1c", "size": 129956, "license": "Apache-2.0 OR BSD-2-Clause"},
    {"name": "pygments", "version": "2.21.0", "url": "https://files.pythonhosted.org/packages/71/46/17f022dd3e953bf20a04a028a21ec746d942f8d2af30fa0f124fa0e6a684/pygments-2.21.0-py3-none-any.whl", "sha256": "2363c69b61c4a97c838da3b130dcd6468f4848992b21a82f2a63ec34377137d9", "size": 1250147, "license": "BSD-2-Clause"},
    {"name": "requests", "version": "2.34.2", "url": "https://files.pythonhosted.org/packages/a0/f4/c67b0b3f1b9245e8d266f0f112c500d50e5b4e83cb6f3b71b6528104182a/requests-2.34.2-py3-none-any.whl", "sha256": "2a0d60c172f83ac6ab31e4554906c0f3b3588d37b5cb939b1c061f4907e278e0", "size": 73075, "license": "Apache-2.0"},
    {"name": "roman-numerals", "version": "4.1.0", "url": "https://files.pythonhosted.org/packages/04/54/6f679c435d28e0a568d8e8a7c0a93a09010818634c3c3907fc98d8983770/roman_numerals-4.1.0-py3-none-any.whl", "sha256": "647ba99caddc2cc1e55a51e4360689115551bf4476d90e8162cf8c345fe233c7", "size": 7676, "license": "0BSD OR CC0-1.0"},
    {"name": "snowballstemmer", "version": "3.1.1", "url": "https://files.pythonhosted.org/packages/4c/07/2ebca9b11fb9be7340a818d8d6f63feaebb146be2c4afbd6061701d6df6e/snowballstemmer-3.1.1-py3-none-any.whl", "sha256": "7e207fa178741da09cdee59d3ecec3827ad5f92b1fc5c9ff3755b639f71f5752", "size": 104164, "license": "BSD-3-Clause"},
    {"name": "sphinx", "version": "9.2.0", "url": "https://files.pythonhosted.org/packages/c4/28/a0c50761cd215b7042f4bc617a6bc5c0cd7be62f75bc908e169e28a4d21e/sphinx-9.2.0-py3-none-any.whl", "sha256": "4c3ec13b612712c0d3ce4cbdd9e3eb91e68577e07a8e31f32f21cf178453578c", "size": 3925388, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-applehelp", "version": "2.0.0", "url": "https://files.pythonhosted.org/packages/5d/85/9ebeae2f76e9e77b952f4b274c27238156eae7979c5421fba91a28f4970d/sphinxcontrib_applehelp-2.0.0-py3-none-any.whl", "sha256": "4cd3f0ec4ac5dd9c17ec65e9ab272c9b867ea77425228e68ecf08d6b28ddbdb5", "size": 119300, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-devhelp", "version": "2.0.0", "url": "https://files.pythonhosted.org/packages/35/7a/987e583882f985fe4d7323774889ec58049171828b58c2217e7f79cdf44e/sphinxcontrib_devhelp-2.0.0-py3-none-any.whl", "sha256": "aefb8b83854e4b0998877524d1029fd3e6879210422ee3780459e28a1f03a8a2", "size": 82530, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-htmlhelp", "version": "2.1.0", "url": "https://files.pythonhosted.org/packages/0a/7b/18a8c0bcec9182c05a0b3ec2a776bba4ead82750a55ff798e8d406dae604/sphinxcontrib_htmlhelp-2.1.0-py3-none-any.whl", "sha256": "166759820b47002d22914d64a075ce08f4c46818e17cfc9470a9786b759b19f8", "size": 98705, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-jsmath", "version": "2.0.0", "url": "https://files.pythonhosted.org/packages/da/c2/2965c35b39587d4b7a397f65a9c7d4b942b031061e7ac1ce91782f394a0d/sphinxcontrib_jsmath-2.0.0-py3-none-any.whl", "sha256": "15ca92fe0eec82f0baf91a7efcc51ffacdb605924be6327683a52ebdacb6744c", "size": 78095, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-qthelp", "version": "2.0.0", "url": "https://files.pythonhosted.org/packages/27/83/859ecdd180cacc13b1f7e857abf8582a64552ea7a061057a6c716e790fce/sphinxcontrib_qthelp-2.0.0-py3-none-any.whl", "sha256": "b18a828cdba941ccd6ee8445dbe72ffa3ef8cbe7505d8cd1fa0d42d3f2d5f3eb", "size": 88743, "license": "BSD-2-Clause"},
    {"name": "sphinxcontrib-serializinghtml", "version": "2.0.0", "url": "https://files.pythonhosted.org/packages/52/a7/d2782e4e3f77c8450f727ba74a8f12756d5ba823d81b941f1b04da9d033a/sphinxcontrib_serializinghtml-2.0.0-py3-none-any.whl", "sha256": "6e2cb0eef194e10c27ec0023bfeb25badbbb5868244cf5bc5bdc04e4464bf331", "size": 92072, "license": "BSD-2-Clause"},
    {"name": "urllib3", "version": "2.8.0", "url": "https://files.pythonhosted.org/packages/92/9d/c4e665119135114480843e7ab388fa94d8480650450e6f8e26b70d323a4c/urllib3-2.8.0-py3-none-any.whl", "sha256": "0cf3cae568d36aa9576b28dfb35f11328f1cb974ca7647d9475ebb86c75ac6e3", "size": 135717, "license": "MIT"},
]

SPHINX_WHEELS = [dict(p, file = _file(p["url"])) for p in _PINS]
