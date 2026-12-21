/// The strongest reason to draw attention to a folded branch, in order.
enum ChatFamilyAttention { none, limited, failed, needsInput }

typedef ChatFamilyMember<T> = ({
  T item,
  String id,
  int depth,
  ChatFamilyAttention attention,
});

typedef ChatFamilyRow<T> = ({
  T item,
  int depth,
  int descendants,
  ChatFamilyBranch? through,
  bool opens,
  ChatFamilyAttention foldedAttention,
});

/// Visible family rows and connector depths for a preordered family.
class ChatFamilyRows<T> {
  final rows = <ChatFamilyRow<T>>[];
  final indices = <String, int>{};

  ChatFamilyRows(List<ChatFamilyMember<T>> family, Set<String> folded) {
    final ends = List.filled(family.length, family.length);
    final priority = List.filled(family.length, 0);
    final descendantsPriority = List.filled(family.length, 0);
    for (var i = family.length - 1; i >= 0; i--) {
      final depth = family[i].depth;
      var end = i + 1;
      while (end < family.length && family[end].depth > depth) {
        final score = priority[end];
        if (score > priority[i]) priority[i] = score;
        end = ends[end];
      }
      ends[i] = end;
      descendantsPriority[i] = priority[i];
      final own = family[i].attention.index;
      if (own > priority[i]) priority[i] = own;
    }
    final shown = <int>[];
    for (var i = 0; i < family.length;) {
      shown.add(i);
      i = folded.contains(family[i].id) ? ends[i] : i + 1;
    }
    // A row's lines continue to each successively shallower sibling.
    // Share that chain with nearby rows instead of looking ahead while scrolling.
    final branches = List<ChatFamilyBranch?>.filled(shown.length, null);
    ChatFamilyBranch? branch;
    for (var i = shown.length - 1; i >= 0; i--) {
      final depth = family[shown[i]].depth;
      while (branch != null && branch.depth > depth) {
        branch = branch.next;
      }
      branches[i] = branch;
      if (branch?.depth == depth) branch = branch!.next;
      branch = ChatFamilyBranch(depth, branch);
    }
    for (final (index, at) in shown.indexed) {
      final member = family[at];
      final descendants = ends[at] - at - 1;
      final opens = descendants > 0 && !folded.contains(member.id);
      indices[member.id] = index;
      rows.add((
        item: member.item,
        depth: member.depth,
        descendants: descendants,
        through: branches[index],
        opens: opens,
        foldedAttention: opens
            ? ChatFamilyAttention.none
            : ChatFamilyAttention.values[descendantsPriority[at]],
      ));
    }
  }
}

class ChatFamilyBranch {
  final int depth;
  final ChatFamilyBranch? next;

  const ChatFamilyBranch(this.depth, this.next);
}
