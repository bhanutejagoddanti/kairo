/// Function declarations exposed to Gemini. Gemini can only *request* these;
/// [ToolExecutor] validates arguments and performs (or defers) the work.
library;

Map<String, Object?> _obj(Map<String, Object?> props, {List<String> required = const []}) => {
      'type': 'OBJECT',
      'properties': props,
      if (required.isNotEmpty) 'required': required,
    };

const _str = {'type': 'STRING'};
Map<String, Object?> _s(String d) => {'type': 'STRING', 'description': d};
Map<String, Object?> _i(String d) => {'type': 'INTEGER', 'description': d};
Map<String, Object?> _enum(List<String> v, String d) => {'type': 'STRING', 'enum': v, 'description': d};
Map<String, Object?> _arr(Map<String, Object?> items, String d) => {'type': 'ARRAY', 'items': items, 'description': d};

final _taskItem = _obj({
  'title': _s('Short actionable title, max 200 chars.'),
  'description': _s('Optional details.'),
  'due_at': _s('Deadline as local ISO-8601 "YYYY-MM-DDTHH:MM" (or "YYYY-MM-DD" for end of day). Omit if none.'),
  'priority': _enum(['low', 'medium', 'high', 'urgent'], 'Importance.'),
  'estimated_minutes': _i('Realistic effort estimate in minutes.'),
  'category': _s('One-word area, e.g. study, work, health.'),
  'subtasks': _arr(_str, 'Concrete steps for large goals (3-8 items).'),
  'depends_on': _arr(_str, 'Titles of other tasks in this same call, or existing task ids, that must finish first.'),
}, required: ['title']);

final List<Map<String, Object?>> toolDeclarations = [
  {
    'name': 'create_task',
    'description': 'Create one or more tasks. Put every task the user mentioned in one call. '
        'Tasks with an estimate are scheduled automatically when they fit.',
    'parameters': _obj({'tasks': _arr(_taskItem, 'Tasks to create.')}, required: ['tasks']),
  },
  {
    'name': 'update_task',
    'description': 'Change fields of an existing task. Only include fields that change.',
    'parameters': _obj({
      'task_id': _s('Existing task id.'),
      'title': _s('New title.'),
      'description': _s('New description.'),
      'due_at': _s('New deadline, local ISO-8601. Empty string clears it.'),
      'priority': _enum(['low', 'medium', 'high', 'urgent'], 'New priority.'),
      'estimated_minutes': _i('New estimate in minutes.'),
      'status': _enum(['pending', 'in_progress'], 'Use complete_task to finish a task.'),
      'add_subtasks': _arr(_str, 'Subtasks to append.'),
      'add_dependencies': _arr(_str, 'Task ids this task must wait for.'),
    }, required: ['task_id']),
  },
  {
    'name': 'delete_task',
    'description': 'Delete a task permanently. The user is asked to confirm in the app.',
    'parameters': _obj({'task_id': _s('Existing task id.')}, required: ['task_id']),
  },
  {
    'name': 'complete_task',
    'description': 'Mark a task as done.',
    'parameters': _obj({
      'task_id': _s('Existing task id.'),
      'actual_minutes': _i('Optional time actually spent.'),
    }, required: ['task_id']),
  },
  {
    'name': 'get_tasks',
    'description': 'Look up tasks (ids, status, deadlines, schedule).',
    'parameters': _obj({
      'filter': _enum(['open', 'today', 'overdue', 'upcoming', 'done', 'all'], 'Which tasks.'),
      'query': _s('Optional keywords to match title/description.'),
      'limit': _i('Max results, default 10, max 25.'),
    }),
  },
  {
    'name': 'get_availability',
    'description': "Free time slots in the user's working hours, after existing scheduled blocks.",
    'parameters': _obj({'days': _i('How many days ahead, 1-7. Default 2.')}),
  },
  {
    'name': 'generate_schedule',
    'description': 'Place unscheduled open tasks into free time. The app computes exact slots, respecting '
        'deadlines, dependencies, breaks and locked blocks. Pass your recommended order if you have one.',
    'parameters': _obj({
      'task_ids': _arr(_str, 'Tasks to schedule. Omit for all unscheduled open tasks.'),
      'order': _arr(_str, 'Recommended order of task ids (most important first).'),
      'explanation': _s('One sentence on why this order.'),
    }),
  },
  {
    'name': 'reschedule_tasks',
    'description': 'Move scheduled tasks. scope=missed recovers blocks the user missed; scope=tasks re-plans '
        'specific tasks; scope=all re-plans everything. Locked blocks never move. Big changes need user approval.',
    'parameters': _obj({
      'scope': _enum(['missed', 'tasks', 'all'], 'What to reschedule.'),
      'task_ids': _arr(_str, 'For scope=tasks.'),
      'order': _arr(_str, 'Recommended order of task ids.'),
      'explanation': _s('One sentence on why.'),
    }, required: ['scope']),
  },
  {
    'name': 'get_productivity_summary',
    'description': 'Completion rates, overdue/pending counts and estimate accuracy.',
    'parameters': _obj({'period': _enum(['today', 'week', 'month'], 'Period.')}),
  },
];

/// JSON schema for structured goal breakdown (responseSchema).
final Map<String, Object?> breakdownSchema = _obj({
  'subtasks': _arr(
    _obj({
      'title': _s('Concrete, actionable step.'),
      'estimated_minutes': _i('Effort for this step.'),
    }, required: ['title']),
    '3 to 8 ordered steps.',
  ),
  'total_minutes': _i('Sum of the step estimates.'),
  'priority': _enum(['low', 'medium', 'high', 'urgent'], 'Suggested priority for the parent task.'),
  'tip': _s('One short practical tip.'),
}, required: ['subtasks']);
