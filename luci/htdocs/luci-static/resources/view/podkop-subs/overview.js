'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';
'require poll';
'require dom';

var SUBS = '/etc/config/podkop-subs';
var CRON = '/etc/crontabs/root';
var SCRIPT = '/usr/bin/podkop-sub-updater.sh';
var RUNNER = '/usr/libexec/podkop-subs-run';
var FIELDS = [ 'section', 'url', 'include', 'mode', 'type', 'on_empty' ];
var SCHEDULES = [
	[ '', 'Disabled' ], [ '*/15 * * * *', 'Every 15 minutes' ], [ '*/30 * * * *', 'Every 30 minutes' ],
	[ '0 * * * *', 'Hourly' ], [ '0 */6 * * *', 'Every 6 hours' ], [ '0 4 * * *', 'Daily at 04:00' ]
];

function readFile(path) {
	return fs.read(path).catch(function(e) {
		if (e.name === 'NotFoundError') return '';
		throw e;
	});
}

// Comments and malformed lines are kept as they are
function parseSubs(text) {
	var rows = [], other = [];
	(text || '').split('\n').forEach(function(line) {
		var s = line.trim(), p = s.split('::');
		if (!s) return;
		if (s.charAt(0) === '#' || p.length < 6 || p.length > 7) return other.push(line);
		p = p.map(function(v) { return v.trim(); });
		var mode = p[3].toLowerCase();
		if (mode !== 'ifmatch' && mode !== 'ifnotmatch') return other.push(line);
		rows.push({
			section: p[0], url: p[1],
			include: mode === 'ifmatch' ? p[2] : '',
			exclude: [ mode === 'ifnotmatch' ? p[2] : '', p[6] ].filter(Boolean).join('|'),
			type: p[4].toLowerCase(), on_empty: p[5].toLowerCase()
		});
	});
	return { rows: rows, other: other };
}

function noSeparator(id, v) {
	return /::|^:|:$/.test(v || '') ? 'Must not contain "::" or start or end with ":"' : true;
}

return view.extend({
	load: function() {
		return Promise.all([ readFile(SUBS), readFile(CRON), L.resolveDefault(uci.load('podkop')) ]);
	},

	render: function(data) {
		var self = this, parsed = parseSubs(data[0]), m, s, o;
		this.other = parsed.other;

		m = this.map = new form.JSONMap({ sub: parsed.rows }, 'Podkop Subscriptions',
			'Load servers from subscription links into Podkop sections.');
		s = m.section(form.TableSection, 'sub', 'Subscriptions');
		s.anonymous = true;
		s.addremove = true;
		s.sortable = true;

		o = s.option(form.Value, 'section', 'Podkop section');
		o.rmempty = false;
		uci.sections('podkop').forEach(function(sec) {
			if (sec['.type'] !== 'settings') o.value(sec['.name']);
		});
		o.validate = function(id, v) {
			return /^[A-Za-z0-9_-]+$/.test(v) ? true : 'Use letters, digits, "_" or "-"';
		};

		o = s.option(form.Value, 'url', 'Subscription URL');
		o.rmempty = false;
		o.validate = function(id, v) {
			return /^https?:\/\/\S+$/.test(v) ? noSeparator(id, v) : 'Enter an http(s) URL';
		};

		o = s.option(form.Value, 'include', 'Keep matches (regex)');
		o.placeholder = 'all servers';
		o.validate = noSeparator;

		o = s.option(form.Value, 'exclude', 'Exclude matches (regex)');
		o.placeholder = 'nothing';
		o.validate = noSeparator;

		o = s.option(form.ListValue, 'type', 'Type');
		o.value('urltest', 'URLTest');
		o.value('selector', 'Selector');

		o = s.option(form.ListValue, 'on_empty', 'If nothing matches');
		o.value('all', 'Use all servers');
		o.value('skip', 'Skip section');

		var line = data[1].split('\n').filter(function(l) {
			return l.indexOf(SCRIPT) >= 0 && l.trim().charAt(0) !== '#';
		})[0];
		var current = line ? line.trim().split(/\s+/).slice(0, 5).join(' ') : '';
		var choices = SCHEDULES.slice();
		if (!choices.some(function(c) { return c[0] === current; }))
			choices.push([ current, 'Custom: ' + current ]);
		this.schedule = E('select', { 'class': 'cbi-input-select' }, choices.map(function(c) {
			return E('option', { 'value': c[0], 'selected': c[0] === current ? '' : null }, c[1]);
		}));
		this.savedSchedule = current;

		var log = E('pre', { 'style': 'max-height:25em;overflow:auto;white-space:pre-wrap' }, 'Loading…');
		var refresh = function() {
			return fs.exec('/sbin/logread', [ '-e', 'podkop-updater' ]).then(function(r) {
				var lines = (r.stdout || '').trim().split('\n').slice(-100);
				dom.content(log, lines.join('\n') || 'No log entries yet.');
			}).catch(function(e) { dom.content(log, 'Cannot read log: ' + e.message); });
		};
		poll.add(refresh, 5);
		refresh();

		var button = function(label, args, style) {
			return E('button', {
				'class': 'btn cbi-button cbi-button-' + style,
				'click': ui.createHandlerFn(self, 'runUpdate', args)
			}, label);
		};

		return m.render().then(function(node) {
			return E([], [
				node,
				E('div', { 'class': 'cbi-section' }, [
					E('h3', 'Automatic updates'), self.schedule
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', 'Run'),
					E('p', 'Uses the saved settings. Press Save first.'),
					button('Update now', [], 'action'), ' ',
					button('Force update and restart', [ '--force' ], 'negative')
				]),
				E('div', { 'class': 'cbi-section' }, [ E('h3', 'Log'), log ])
			]);
		});
	},

	runUpdate: function(args) {
		return fs.exec(RUNNER, args).then(function(r) {
			if (r.code !== 0) throw new Error(r.stderr || 'exit code ' + r.code);
			ui.addNotification(null, E('p', 'Update started. Watch the log below.'), 'info');
		}).catch(function(e) {
			ui.addNotification(null, E('p', 'Failed to start: ' + e.message), 'error');
		});
	},

	saveSchedule: function() {
		var value = this.schedule.value, self = this;
		if (value === this.savedSchedule) return Promise.resolve();
		return readFile(CRON).then(function(text) {
			var lines = text.split('\n').filter(function(l) { return l && l.indexOf(SCRIPT) < 0; });
			if (value) lines.push(value + ' ' + SCRIPT + ' >/dev/null 2>&1');
			return fs.write(CRON, lines.join('\n') + '\n');
		}).then(function() {
			return fs.exec('/etc/init.d/cron', [ 'restart' ]);
		}).then(function() { self.savedSchedule = value; });
	},

	handleSave: function() {
		var self = this, map = this.map;
		return map.save().then(function() {
			var out = map.data.sections('json', 'sub').map(function(row) {
				row.mode = 'ifmatch';
				var cols = FIELDS.map(function(f) { return (row[f] || '').trim(); });
				if ((row.exclude || '').trim()) cols.push(row.exclude.trim());
				return cols.join(' :: ');
			});
			return fs.write(SUBS, self.other.concat(out).join('\n') + '\n');
		}).then(function() {
			return self.saveSchedule();
		}).then(function() {
			ui.addNotification(null, E('p', 'Settings saved.'), 'info');
		}).catch(function(e) {
			ui.addNotification(null, E('p', 'Save failed: ' + e.message), 'error');
		});
	},

	handleSaveApply: null,
	handleReset: null
});
